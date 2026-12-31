# What the windows look like (#881), in Windows' light and dark: the main window without a session,
# then with some, pages of the settings, then an open session's terminals, notes and web view (#896,
# `LookProof`). Screenshots for a person to judge, not a check of what
# they show; it fails when a window does not come.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -Namespace PolyvibeLook -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
public struct Rect { public int Left, Top, Right, Bottom; }
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr FindWindowW(string name, string title);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool ShowWindow(System.IntPtr window, int command);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool MoveWindow(System.IntPtr window, int x, int y, int width, int height, bool repaint);
[System.Runtime.InteropServices.DllImport("user32.dll")]
static extern int GetDisplayConfigBufferSizes(uint flags, out uint paths, out uint modes);
[System.Runtime.InteropServices.DllImport("user32.dll")]
static extern int QueryDisplayConfig(uint flags, ref uint paths, byte[] pathInfo, ref uint modes, byte[] modeInfo, System.IntPtr topology);
[System.Runtime.InteropServices.DllImport("user32.dll")]
static extern int DisplayConfigSetDeviceInfo(byte[] request);
// What Windows' Settings does for "Scale": undocumented, so its answer is only reported. `steps`
// from the scale recommended for the screen: 100, 125, 150 percent.
public static int SetScale(int steps) {
  uint paths, modes;
  int error = GetDisplayConfigBufferSizes(2, out paths, out modes);
  if (error != 0) return error;
  byte[] path = new byte[72 * paths], mode = new byte[64 * modes];
  error = QueryDisplayConfig(2, ref paths, path, ref modes, mode, System.IntPtr.Zero);
  if (error != 0) return error;
  byte[] request = new byte[24];
  System.BitConverter.GetBytes(-4).CopyTo(request, 0);
  System.BitConverter.GetBytes(24).CopyTo(request, 4);
  System.Array.Copy(path, 0, request, 8, 12);
  System.BitConverter.GetBytes(steps).CopyTo(request, 20);
  return DisplayConfigSetDeviceInfo(request);
}
[System.Runtime.InteropServices.DllImport("dwmapi.dll")]
public static extern int DwmGetWindowAttribute(System.IntPtr window, int attribute, out Rect value, int size);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr window, uint message, System.IntPtr wparam, string lparam, uint flags, uint timeout, out System.IntPtr result);
'@
. (Join-Path $PSScriptRoot 'stack-windows.ps1')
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
$server = $null
$problems = @()

# What Windows wrote of the last programs that stopped: where, and on what exception.
function Write-Crash {
  Start-Sleep -Seconds 3
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error' } -MaxEvents 2 `
    -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "$($_.TimeCreated) $($_.Message)" }
}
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
# The main window small, then as large as the screen, then with its sidebar folded: put back after.
function Save-Sizes([string] $Mode) {
  $process.Refresh()
  $window = $process.MainWindowHandle
  $rect = New-Object PolyvibeLook.Native+Rect
  [PolyvibeLook.Native]::DwmGetWindowAttribute($window, 9, [ref]$rect, 16) | Out-Null
  [PolyvibeLook.Native]::MoveWindow($window, 40, 40, 860, 600, $true) | Out-Null
  Save-Window "main-small-$Mode"
  # A long conversation at the least width: what lays out the most.
  Ask 'sample 400'
  Start-Sleep -Seconds 3
  Ask 'sample 8'
  Start-Sleep -Seconds 1
  Assert-Stack $process 'a long conversation in a narrow window'
  [PolyvibeLook.Native]::ShowWindow($window, 3) | Out-Null
  Save-Window "main-maximised-$Mode"
  [PolyvibeLook.Native]::ShowWindow($window, 9) | Out-Null
  [PolyvibeLook.Native]::MoveWindow($window, $rect.Left, $rect.Top, $rect.Right - $rect.Left, $rect.Bottom - $rect.Top, $true) | Out-Null
  Set-Sidebar $false
  Save-Window "main-folded-$Mode"
  Set-Sidebar $true
}
# Folds or unfolds the sidebar with its shortcut. If nothing happens, says what had the keyboard and
# presses the title bar's button, so that the screenshots are taken; the script then fails at its end.
function Set-Sidebar([bool] $Shown) {
  $what = if ($Shown) { 'Show Sidebar' } else { 'Hide Sidebar' }
  Start-Sleep -Milliseconds 500
  [PolyvibeLook.Native]::SetForegroundWindow($process.MainWindowHandle) | Out-Null
  [System.Windows.Forms.SendKeys]::SendWait('%+(0)')
  try { Expect $what { param($r) $r.sidebarShown -eq $Shown } 8; "OK: $what, with its shortcut"; return } catch {
    if ($process.HasExited) { throw }
  }
  $focused = [System.Windows.Automation.AutomationElement]::FocusedElement.Current
  $script:problems += "FAILED: $what, with its shortcut; the keyboard was in '$($focused.Name)', $($focused.ClassName), process $($focused.ProcessId) and not $($process.Id)"
  $script:problems[-1]
  $named = New-Object System.Windows.Automation.AndCondition (
    (New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), $what),
    (New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty), ([System.Windows.Automation.ControlType]::Button)))
  $button = [System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle).FindFirst('Descendants', $named)
  if (-not $button) { throw "FAILED: no button $what" }
  $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Expect "$what, with its button" { param($r) $r.sidebarShown -eq $Shown } 8
}
# The line the sidebar shows as selected, to a screen reader and to the eye.
function Assert-Selected([string] $Name) {
  $selected = New-Object System.Windows.Automation.AndCondition (
    (New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.SelectionItemPattern]::IsSelectedProperty), $true),
    (New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::ControlTypeProperty), ([System.Windows.Automation.ControlType]::ListItem)))
  $names = @([System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle).FindAll('Descendants', $selected) |
    ForEach-Object { $_.Current.Name })
  if ($names.Count -eq 1 -and $names[0] -like "$Name*") { "OK: selected in the sidebar: $names"; return }
  $script:problems += "FAILED: selected in the sidebar: '$($names -join "', '")', not '$Name'"
  $script:problems[-1]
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
  if ($process.HasExited) { throw "FAILED: the application ended, exit code 0x$('{0:X8}' -f $process.ExitCode) ($Name)" }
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

# The application in another language. Those of a runner cannot be changed: its English is replaced.
function Copy-Translated([string] $Language) {
  $folder = Join-Path $work "Polyvibe-$Language"
  $copy = Join-Path $folder (Split-Path -Leaf $Executable)
  if (Test-Path $copy) { return $copy }
  Copy-Item -Recurse (Split-Path $Executable) $folder
  Get-ChildItem $folder -Filter "Vibe*.$Language.json" | ForEach-Object {
    Copy-Item -Force $_.FullName ($_.FullName -replace "\.$Language\.json$", '.en.json')
  }
  $copy
}
# The title bar in a language whose menus are long, at a width where they have little room: the web
# view's button (#918) keeps its place before the settings' and the window's own buttons.
function Save-LongLanguage([string] $Language, [int] $Width) {
  $script:reportPath = Join-Path $work "report-narrow-$Language.json"
  $env:VIBE_DATA_DIRECTORY = Join-Path $work 'light-6'
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $script:process = Start-Process (Copy-Translated $Language) -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  $null = $process.Handle
  Expect "the sessions are shown, $Language" { param($r) $r.sessions -eq 6 } 240
  Ask 'select Session 5'
  Expect "the web view's button, $Language" { param($r) $r.webButton -and $r.webButton -notlike '*Web View*' }
  Ask "size ${Width}x640"
  try { Expect "the window is $Width wide, $Language" { param($r) $r.windowWidth -eq $Width } 20 } catch {
    if ($process.HasExited) { throw }
    $script:problems += "$_"
    $script:problems[-1]
  }
  Save-Window "narrow-$Language"
  $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
  $point = @($r.webButtonPoint)
  $right = if ($point.Count -eq 2) { $point[0] - $r.windowPoint[0] + 20 } else { [double]::PositiveInfinity }
  # The settings' button and its margins, 48 points, and the window's three, 46 each.
  $said = "the web view's button ends at $right of $($r.windowWidth), $Language"
  if ($right -gt $r.windowWidth - 48 - 138 + 1) {
    $script:problems += "FAILED: pushed towards the window's buttons, $said"
    $script:problems[-1]
  } else { "OK: $said" }
  Stop-Process -Id $process.Id -Force
  $process.WaitForExit()
}

# The names of the sidebar's columns, whole: in the height asked for before anything was drawn, and as
# drawn. The application is started at each scale, as a user has it: resized, it lays them out again.
# 175 % is the most Windows gives a screen of 1920 by 1080.
function Test-Columns {
  $executables = [ordered]@{ en = $Executable; fr = (Copy-Translated 'fr') }
  $expected = @{ en = 'In Progress'; fr = 'En cours' }
  $env:VIBE_DATA_DIRECTORY = Join-Path $work 'light-6'
  foreach ($step in 0..3) {
    $scale = 100 + 25 * $step
    $answer = [PolyvibeLook.Native]::SetScale($step)
    if ($answer) { throw "FAILED: the scale of $scale % was refused, $answer" }
    Start-Sleep -Seconds 2
    foreach ($language in $executables.Keys) {
      $script:reportPath = Join-Path $work "report-columns-$language-$scale.json"
      $env:POLYVIBE_CREATION_REPORT = $reportPath
      $script:process = Start-Process $executables[$language] -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
      $null = $process.Handle
      Expect "the columns in $language at $scale %" { param($r) $r.sessions -eq 6 -and $r.columns.titles -contains $expected[$language] -and [Math]::Abs($r.columns.scale * 100 - $scale) -lt 1 } 240
      Save-Window "columns-$language-$scale"
      Assert-Inside "in $language at $scale %" $scale
      $columns = (Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).columns
      $said = "the columns in $language at $scale %: asked $($columns.asked), needed $($columns.needed), $($columns.room) under the names"
      if ($columns.asked -lt $columns.needed - 0.5 -or $columns.room -lt 4) {
        $script:problems += "FAILED: cut, $said"
        $script:problems[-1]
      } else { "OK: $said" }
      Stop-Process -Id $process.Id -Force
      $process.WaitForExit()
    }
  }
  [PolyvibeLook.Native]::SetScale(0) | Out-Null
  Start-Sleep -Seconds 2
}

# An open session, its agent the stand-in of the terminals' proof, its pages served on this machine.
function Save-SessionScreens([string] $Mode) {
  $data = Join-Path $work "session-$Mode"
  $project = Join-Path $data 'project'
  New-Item -ItemType Directory -Force (Join-Path $project '.claude\worktrees\feat-488') | Out-Null
  $sessions = [IO.File]::ReadAllText($fixture)
  $sessions = $sessions.Replace('/Users/someone/Projects/polyvibe', $project.Replace('\', '\\'))
  $sessions = $sessions -replace '("providerID"\s*:\s*)"claude"', '$1"claude-code"'
  [IO.File]::WriteAllText((Join-Path $data 'sessions.json'), $sessions)
  $script:reportPath = Join-Path $work "report-session-$Mode.json"
  $env:VIBE_DATA_DIRECTORY = $data
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $path = $env:PATH
  Remove-Item Env:VIBE_ENABLE_MOCK_AGENT -ErrorAction SilentlyContinue
  $env:PATH = "$agent;$path"
  try {
    $script:process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output "app-session-$Mode.log") -RedirectStandardError (Join-Path $Output "app-session-$Mode.err.log")
    $null = $process.Handle
  } finally {
    $env:PATH = $path
    $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  }
  Expect 'the session is listed' { param($r) $r.sessions -gt 0 } 240
  foreach ($screen in 'block', 'session', 'archived', 'archivedLeft', 'agent', 'drawer', 'ended', 'usage', 'quotas', 'notes', 'notesWindow', 'aside', 'asideWindow', 'webEmpty', 'web', 'webQuestion', 'webTrace') {
    Ask "screen $screen"
    Expect "the screen $screen, or why not" { param($r) $r.screen -eq $screen -or $r.screenProblem -eq $screen }
    Start-Sleep -Seconds 2
    Save-Screen "screen-$screen-$Mode"
    Expect "the screen $screen" { param($r) $r.screen -eq $screen } 2
  }
  # As a user would, narrower than the two side by side: no bare band may be left at the bottom.
  $process.Refresh()
  [PolyvibeLook.Native]::MoveWindow($process.MainWindowHandle, 40, 40, 916, 800, $true) | Out-Null
  Start-Sleep -Seconds 3
  Save-Screen "screen-webTurn-$Mode"
  Expect 'the web view in turn, down to the bottom of the window' { param($r) $r.webInTurn -and [Math]::Abs($r.bareBand) -le 2 } 5
}
# What the agents ask (#896): in the sidebar, in the conversation, in the floating panel; then a
# question of the window's.
function Save-RequestScreens([string] $Mode) {
  Start-Requests $Mode $Executable
  foreach ($screen in 'palette', 'paletteFolded', 'request', 'question', 'panel', 'panelQuestion', 'menu', 'dialog') {
    Show-Request $screen
    Save-Screen "requests-$screen-$Mode"
    Expect "the screen $screen" { param($r) $r.screen -eq $screen } 2
  }
}
# The title bar with the most in it: a request that waits, the sidebar folded (#922), in Ukrainian,
# where its words are long, in a narrow window.
function Save-LongRequest {
  Start-Requests 'uk' (Copy-Translated 'uk')
  foreach ($screen in 'palette', 'paletteFolded') {
    Show-Request $screen
    Expect "the screen $screen, uk" { param($r) $r.screen -eq $screen } 2
  }
  Ask 'size 760x640'
  Expect 'the window is narrow, its request still told' { param($r)
    $r.windowWidth -ge 760 -and $r.windowWidth -lt 860 -and $r.requestsButton -and @($r.requestsButtonPoint).Count -eq 2 -and
    @($r.asideButtonPoint).Count -eq 2 }
  Save-Window 'narrow-request-uk'
}
function Show-Request([string] $Screen) {
  Ask "screen $Screen"
  # Two agents start first, each a PowerShell.
  Expect "the screen $Screen, or why not" { param($r) $r.screen -eq $Screen -or $r.screenProblem -eq $Screen } 150
  Start-Sleep -Seconds 2
}
function Start-Requests([string] $Mode, [string] $Program) {
  $data = Join-Path $work "requests-$Mode"
  New-Item -ItemType Directory $data | Out-Null
  $script:reportPath = Join-Path $work "report-requests-$Mode.json"
  $env:VIBE_DATA_DIRECTORY = $data
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  # Held: an agent that ends asks nothing.
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $script:process = Start-Process $Program -PassThru -RedirectStandardOutput (Join-Path $Output "app-requests-$Mode.log") -RedirectStandardError (Join-Path $Output "app-requests-$Mode.err.log")
  Remove-Item Env:VIBE_MOCK_BEHAVIOUR
  $null = $process.Handle
  Expect 'the window without a session' { param($r) $r.sessions -eq 0 } 240
}
# The notifications of the requests, which outlive the application: the notifications' journey, on the
# same machine, finds the bell of the notification center by its place when the center is empty.
# Windows PowerShell projects WinRT; PowerShell 7 no longer does.
function Clear-Toast {
  $script = "[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime] | Out-Null; " +
    "Get-ChildItem 'HKCU:\Software\Classes\AppUserModelId' -ErrorAction SilentlyContinue | " +
    "Where-Object { `$_.PSChildName -like 'com.hadrienl.VibeManager.Isolated*' } | ForEach-Object { " +
    "`$history = [Windows.UI.Notifications.ToastNotificationManager]::History; `$history.Clear(`$_.PSChildName); " +
    "'Notifications left by ' + `$_.PSChildName + ': ' + @(`$history.GetHistory(`$_.PSChildName)).Count }"
  powershell.exe -NoProfile -Command $script | Out-Host
}
# A first window, without a kept place: whole in the screen's work area.
function Assert-Inside([string] $What, [double] $Scale = 100) {
  $process.Refresh()
  $rect = New-Object PolyvibeLook.Native+Rect
  [PolyvibeLook.Native]::DwmGetWindowAttribute($process.MainWindowHandle, 9, [ref]$rect, 16) | Out-Null
  $points = [System.Windows.Forms.Screen]::FromHandle($process.MainWindowHandle).WorkingArea
  # The frame is in the screen's pixels, the work area in points: this script knows no scale.
  $area = @{}
  foreach ($side in 'Left', 'Top', 'Right', 'Bottom') { $area[$side] = [Math]::Round($points.$side * $Scale / 100) }
  $said = "the first window $What, $($rect.Left),$($rect.Top) to $($rect.Right),$($rect.Bottom), in $($area.Left),$($area.Top) to $($area.Right),$($area.Bottom)"
  if ($rect.Left -lt $area.Left -or $rect.Top -lt $area.Top -or $rect.Right -gt $area.Right -or $rect.Bottom -gt $area.Bottom) {
    $script:problems += "FAILED: out of the screen, $said"
    $script:problems[-1]
  } else { "OK: $said" }
}
# The whole screen: a popover and the notes' window are windows of their own.
function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "windows-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
  "OK: $Name"
}

try {
  $agent = Join-Path $work 'agent'
  New-Item -ItemType Directory $agent | Out-Null
  & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$agent\claude.exe" (Join-Path $PSScriptRoot 'terminals-agent\claude.cs')
  if ($LASTEXITCODE -ne 0) { throw "The stand-in for the agent was not built: $LASTEXITCODE" }
  $env:POLYVIBE_WEB_MOCK_DEVICES = '1'
  $server = Start-Process $python -NoNewWindow -PassThru `
    -ArgumentList ('"' + (Join-Path $PSScriptRoot 'web-pages.py') + '" 8506 8507') `
    -RedirectStandardError (Join-Path $Output 'pages.log')
  # The runner's screen is smaller than the window. Put back at the end.
  $screen = 'Set-DisplayResolution'
  if (Get-Command $screen -ErrorAction SilentlyContinue) { & $screen -Width 1920 -Height 1080 -Force }
  # What this machine can show of Windows 11: the fonts, and Mica, which needs transparency.
  $fonts = (New-Object System.Drawing.Text.InstalledFontCollection).Families.Name
  foreach ($font in 'Segoe UI Variable', 'Segoe Fluent Icons', 'Segoe MDL2 Assets', 'Cascadia Mono') {
    "$font installed: $([bool] ($fonts -like "$font*"))"
  }
  "Windows $([Environment]::OSVersion.Version), transparency: $((Get-ItemProperty $registry -Name EnableTransparency -ErrorAction SilentlyContinue).EnableTransparency)"
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  foreach ($mode in 'light', 'dark') {
    Set-Mode $(if ($mode -eq 'light') { 1 } else { 0 })
    foreach ($sessions in 0, 6) {
      $data = Join-Path $work "$mode-$sessions"
      New-Item -ItemType Directory $data | Out-Null
      if ($sessions) {
        $made = Start-Process $python -NoNewWindow -Wait -PassThru `
          -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), "$sessions", '3' `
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
        Save-Window "conversation-$mode"
        Save-Sizes $mode
        if ($mode -eq 'light') {
          foreach ($scale in @(1, 125), @(2, 150)) {
            $answer = [PolyvibeLook.Native]::SetScale($scale[0])
            "Scale of $($scale[1]) %: $(if ($answer) { "refused, $answer" } else { 'set' })"
            if ($answer) { continue }
            Start-Sleep -Seconds 3
            Save-Window "conversation-scale-$($scale[1])"
          }
          [PolyvibeLook.Native]::SetScale(0) | Out-Null
          Start-Sleep -Seconds 3
        }
        [System.Windows.Forms.SendKeys]::SendWait('^+n')
        Expect 'the draft' { param($r) $r.stage -eq 'draft' }
        Save-Window "draft-$mode"
        Assert-Selected 'New Session'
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
      Assert-Stack $process "every window, $sessions sessions, $mode"
      Stop-Process -Id $process.Id -Force
      $process.WaitForExit()
    }
    if ($mode -eq 'light') {
      Save-LongLanguage 'uk' 760
      # Little more than Open Quickly needs to keep its words beside French menus (`ShellTitleBar.fit`).
      Save-LongLanguage 'fr' 960
      Save-LongRequest
      Stop-Process -Id $process.Id -Force
      $process.WaitForExit()
    }
    Save-SessionScreens $mode
    Assert-Stack $process "the screens of a session, $mode"
    Stop-Process -Id $process.Id -Force
    $process.WaitForExit()
    Save-RequestScreens $mode
    Stop-Process -Id $process.Id -Force
    $process.WaitForExit()
  }
  Set-Mode 1
  Test-Columns
  if ($problems) { throw ($problems -join "`n") }
} catch {
  # What the stand-in agents reported: whether a request was ever asked (#915).
  Get-ChildItem (Join-Path $work 'requests-*\AgentActivity\*.log') -ErrorAction SilentlyContinue | ForEach-Object {
    $mode = $_.Directory.Parent.Name
    Copy-Item $_.FullName (Join-Path $Output "agent-$mode-$($_.Name)") -ErrorAction SilentlyContinue
  }
  Write-Crash
  throw
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Clear-Toast
  if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force }
  [PolyvibeLook.Native]::SetScale(0) | Out-Null
  if (Get-Command $screen -ErrorAction SilentlyContinue) { & $screen -Width 1024 -Height 768 -Force }
  if ($original) { Set-Mode $original.AppsUseLightTheme }
  else { Remove-ItemProperty $registry AppsUseLightTheme -ErrorAction SilentlyContinue }
  foreach ($name in 'VIBE_DATA_DIRECTORY', 'VIBE_TERMINAL_HOST', 'VIBE_ENABLE_MOCK_AGENT', 'VIBE_MOCK_BEHAVIOUR', 'POLYVIBE_CREATION_REPORT', 'POLYVIBE_WEB_MOCK_DEVICES') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
  }
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
