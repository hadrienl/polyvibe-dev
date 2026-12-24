# The portable archive on a machine without the Windows App Runtime 1.5 (#514), as the runner is:
# Polyvibe says what is missing, offers Microsoft's page and leaves, without installing anything. The
# runtime is then installed as a person would, from Microsoft's file, for the journeys that follow.
#
# Usage: app-runtime-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\windows\tools.ps1')
New-Item -ItemType Directory -Force $Output | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeRuntime -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr GetDlgItem(System.IntPtr window, int item);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern int GetWindowTextW(System.IntPtr window, System.Text.StringBuilder text, int length);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool PostMessageW(System.IntPtr window, uint message, System.IntPtr command, System.IntPtr control);
'@

function Test-AppRuntime { [bool] (Get-AppxPackage -Name 'Microsoft.WindowsAppRuntime.1.5*') }

$failures = @()
if (Test-AppRuntime) {
  # Not a failure: a runner that comes with it has nothing to say.
  Write-Host '::warning::The runner has the Windows App Runtime 1.5 already: its absence was not tried.'
} else {
  $env:VIBE_DATA_DIRECTORY = Join-Path $env:RUNNER_TEMP 'polyvibe-without-runtime'
  New-Item -ItemType Directory -Force $env:VIBE_DATA_DIRECTORY | Out-Null
  $process = Start-Process -FilePath $Executable -PassThru
  $null = $process.Handle
  $deadline = (Get-Date).AddSeconds(60)
  while (-not $process.HasExited -and $process.MainWindowHandle -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 200
    $process.Refresh()
  }
  Start-Sleep -Seconds 1
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $bitmap.Save((Join-Path $Output 'without-runtime.png'))
  $graphics.Dispose(); $bitmap.Dispose()
  $title = $process.MainWindowTitle
  $text = New-Object System.Text.StringBuilder 2000
  if (-not $process.HasExited) {
    # The text of a message box of Windows' own, then its No button.
    [PolyvibeRuntime.Native]::GetWindowTextW([PolyvibeRuntime.Native]::GetDlgItem($process.MainWindowHandle, 0xFFFF), $text, 2000) | Out-Null
    [PolyvibeRuntime.Native]::PostMessageW($process.MainWindowHandle, 0x0111, [IntPtr]7, [IntPtr]::Zero) | Out-Null
  }
  Write-Host "$title`n$text"
  if ($title -notmatch 'Windows App Runtime 1\.5' -or "$text" -notmatch 'Windows App SDK 1\.5') { $failures += 'It does not say what is missing' }
  if (-not $process.WaitForExit(15000)) { Stop-Process -Id $process.Id -Force; $failures += 'It did not leave' }
  elseif ($process.ExitCode -ne 1) { $failures += "It left with the code $($process.ExitCode)" }
  if (Test-AppRuntime) { $failures += 'It installed the runtime' }
  Remove-Item Env:VIBE_DATA_DIRECTORY

  # The very file the installer downloads: one place says it.
  $script = Get-Content -Raw (Join-Path $PSScriptRoot '..\windows\installer.iss')
  if ($script -notmatch '#define AppRuntimeUrl "([^"]+)"') { throw 'No AppRuntimeUrl in installer.iss' }
  $address = $Matches[1]
  if ($script -notmatch '#define AppRuntimeHash "([^"]+)"') { throw 'No AppRuntimeHash in installer.iss' }
  $installer = Join-Path $env:RUNNER_TEMP 'WindowsAppRuntimeInstall-x64.exe'
  Get-PinnedFile -Uri $address -Hash $Matches[1] -Path $installer
  $run = Start-Process -FilePath $installer -ArgumentList '--quiet' -PassThru -Wait
  if (-not (Test-AppRuntime)) { throw "The Windows App Runtime was not installed: $($run.ExitCode)" }
}
Get-AppxPackage -Name 'Microsoft.WindowsAppRuntime.1.5*' | Select-Object Name, Version, Architecture | Format-Table
if ($failures) { throw ($failures -join '; ') }
'OK: without the Windows App Runtime, Polyvibe says so and leaves.'
