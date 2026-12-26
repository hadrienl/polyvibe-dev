# What the windows look like (#881), in Windows' light and dark: the main window without a session,
# then with some, and pages of the settings. Screenshots for a person to judge, not a check of what
# they show; it fails when a window does not come.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeLook -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
public struct Rect { public int Left, Top, Right, Bottom; }
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr FindWindowW(string name, string title);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("dwmapi.dll")]
public static extern int DwmGetWindowAttribute(System.IntPtr window, int attribute, out Rect value, int size);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr window, uint message, System.IntPtr wparam, string lparam, uint flags, uint timeout, out System.IntPtr result);
'@
[PolyvibeLook.Native]::SetProcessDPIAware() | Out-Null
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$work = Join-Path $env:RUNNER_TEMP ("look-" + [guid]::NewGuid())
New-Item -ItemType Directory $work | Out-Null
$registry = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$original = Get-ItemProperty $registry -Name AppsUseLightTheme -ErrorAction SilentlyContinue
$fixture = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json'
$python = (Get-Command python -ErrorAction Stop).Source
$process = $null
$reportPath = $null

function Set-Mode([int] $Light) {
  New-Item -Path $registry -Force | Out-Null
  Set-ItemProperty $registry AppsUseLightTheme $Light -Type DWord
  $result = [IntPtr]::Zero
  [PolyvibeLook.Native]::SendMessageTimeout([IntPtr]0xffff, 0x001a, [IntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$result) | Out-Null
}
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 60) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { throw "FAILED: the application ended, exit code $($process.ExitCode) ($What)" }
    try {
      $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if (& $Condition $r) { return }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 200
  }
  throw "FAILED: $What"
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}
# The window of that title, or of the process: as DWM draws it, without the shadow around it.
function Save-Window([string] $Name, [string] $Title) {
  $window = [IntPtr]::Zero
  $deadline = (Get-Date).AddSeconds(20)
  while ($window -eq [IntPtr]::Zero -and (Get-Date) -lt $deadline) {
    $process.Refresh()
    $window = if ($Title) { [PolyvibeLook.Native]::FindWindowW([NullString]::Value, $Title) } else { $process.MainWindowHandle }
    if ($window -eq [IntPtr]::Zero) { Start-Sleep -Milliseconds 200 }
  }
  Start-Sleep -Seconds 2
  if ($window -eq [IntPtr]::Zero) { throw "FAILED: no window for $Name" }
  [PolyvibeLook.Native]::SetForegroundWindow($window) | Out-Null
  Start-Sleep -Milliseconds 700
  $rect = New-Object PolyvibeLook.Native+Rect
  [PolyvibeLook.Native]::DwmGetWindowAttribute($window, 9, [ref]$rect, 16) | Out-Null
  $bitmap = New-Object System.Drawing.Bitmap ($rect.Right - $rect.Left), ($rect.Bottom - $rect.Top)
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($rect.Left, $rect.Top, 0, 0, $bitmap.Size)
    $bitmap.Save((Join-Path $Output "windows-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
  "OK: $Name"
}

try {
  # The runner's screen is smaller than the window. Put back at the end.
  $screen = 'Set-DisplayResolution'
  if (Get-Command $screen -ErrorAction SilentlyContinue) { & $screen -Width 1920 -Height 1080 -Force }
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  foreach ($mode in 'light', 'dark') {
    Set-Mode $(if ($mode -eq 'light') { 1 } else { 0 })
    foreach ($sessions in 0, 6) {
      $data = Join-Path $work "$mode-$sessions"
      New-Item -ItemType Directory $data | Out-Null
      if ($sessions) {
        $made = Start-Process $python -NoNewWindow -Wait -PassThru `
          -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), "$sessions" `
          -RedirectStandardInput $fixture -RedirectStandardOutput (Join-Path $data 'sessions.json')
        if ($made.ExitCode -ne 0) { throw 'The sessions were not written' }
      }
      $reportPath = Join-Path $work "report-$mode-$sessions.json"
      $env:VIBE_DATA_DIRECTORY = $data
      $env:POLYVIBE_CREATION_REPORT = $reportPath
      $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
      $null = $process.Handle
      Expect 'the sessions are shown' { param($r) $r.sessions -eq $sessions } 240
      if (-not $sessions) {
        Save-Window "main-empty-$mode"
      } else {
        Save-Window "main-sessions-$mode"
        # The screens #881 has not redrawn yet: they must read on its surfaces.
        Ask 'sample 8'
        Save-Window "other-conversation-$mode"
        [System.Windows.Forms.SendKeys]::SendWait('^+n')
        Expect 'the draft' { param($r) $r.stage -eq 'draft' }
        Save-Window "other-draft-$mode"
        [System.Windows.Forms.SendKeys]::SendWait('^+p')
        Expect 'Open Quickly' { param($r) $r.stage -eq 'quickOpen' }
        Save-Window "other-quick-open-$mode"
        [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
        Ask 'page conversation'
        Expect 'the conversation page' { param($r) $r.settings -eq 'conversation' }
        Save-Window "settings-conversation-$mode" 'Settings'
        # The panel that makes a theme, its description on two lines (#887), then empty.
        Ask 'workshop A forest at night: moss greens, quiet, easy on the eyes.|Darker code, and an amber accent for the links and the buttons, so that the page stays calm.'
        Expect 'the description' { param($r) $r.themePrompt.StartsWith('A forest') }
        Save-Window "settings-theme-$mode" 'Settings'
        Ask 'workshop |'
        Expect 'no description' { param($r) $r.themePrompt.Trim() -eq '' }
        Save-Window "settings-theme-empty-$mode" 'Settings'
        Ask 'settings 0'
        Expect 'the general page' { param($r) $r.settings -eq '' }
        Save-Window "settings-general-$mode" 'Settings'
        $pages = (Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).settingsPages
        for ($page = 2; $page -lt $pages; $page++) {
          Ask "settings $page"
          Start-Sleep -Milliseconds 500
          Save-Window ("other-settings-{0:00}-$mode" -f $page) 'Settings'
        }
      }
      Stop-Process -Id $process.Id -Force
      $process.WaitForExit()
    }
  }
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  if (Get-Command $screen -ErrorAction SilentlyContinue) { & $screen -Width 1024 -Height 768 -Force }
  if ($original) { Set-Mode $original.AppsUseLightTheme }
  else { Remove-ItemProperty $registry AppsUseLightTheme -ErrorAction SilentlyContinue }
  foreach ($name in 'VIBE_DATA_DIRECTORY', 'VIBE_TERMINAL_HOST', 'VIBE_ENABLE_MOCK_AGENT', 'POLYVIBE_CREATION_REPORT') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
  }
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
