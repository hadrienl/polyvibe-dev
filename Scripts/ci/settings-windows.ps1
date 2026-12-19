# Launch the real settings window, then change the system preference twice without relaunching.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeSettings -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet=System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr window, uint message, System.IntPtr wparam, string lparam, uint flags, uint timeout, out System.IntPtr result);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("settings-" + [guid]::NewGuid())
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$original = Get-ItemProperty $registry -Name AppsUseLightTheme -ErrorAction SilentlyContinue
$process = $null
function Set-Mode([int] $Light) {
  New-Item -Path $registry -Force | Out-Null
  Set-ItemProperty $registry AppsUseLightTheme $Light -Type DWord
  $result = [IntPtr]::Zero
  [PolyvibeSettings.Native]::SendMessageTimeout([IntPtr]0xffff, 0x001a, [IntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$result) | Out-Null
}
try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:POLYVIBE_SETTINGS_REPORT = Join-Path $Output 'report.json'
  Set-Mode 1
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  foreach ($mode in @('light', 'dark', 'light')) {
    Set-Mode $(if ($mode -eq 'light') { 1 } else { 0 })
    $deadline = (Get-Date).AddMinutes(4)
    $matched = $false
    while ((Get-Date) -lt $deadline) {
      if ($process.HasExited) { throw 'Application exited before rendering Settings' }
      try {
        $report = Get-Content $env:POLYVIBE_SETTINGS_REPORT -Raw | ConvertFrom-Json
        $matched = $report.dark -eq ($mode -eq 'dark') -and $report.page -eq 'general' -and $report.rows -contains 'confirm-stopping'
      } catch { $matched = $false }
      if ($matched) { break }
      Start-Sleep -Milliseconds 200
    }
    if (-not $matched) { throw "Settings appearance did not become $mode" }
    Start-Sleep -Seconds 2
    Copy-Item $env:POLYVIBE_SETTINGS_REPORT (Join-Path $Output "report-$mode.json") -Force
    $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
    $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
    try {
      $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
      $bitmap.Save((Join-Path $Output "settings-$mode.png"))
    } finally { $graphics.Dispose(); $bitmap.Dispose() }
    "OK: settings window in $mode mode, process $($process.Id)"
  }
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  if ($original) { Set-Mode $original.AppsUseLightTheme }
  else { Remove-ItemProperty $registry AppsUseLightTheme -ErrorAction SilentlyContinue }
  Remove-Item Env:POLYVIBE_SETTINGS_REPORT -ErrorAction SilentlyContinue
  Remove-Item Env:VIBE_DATA_DIRECTORY -ErrorAction SilentlyContinue
  Remove-Item Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  if (Test-Path $data) { Remove-Item -Recurse -Force $data }
}
