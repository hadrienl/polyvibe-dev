# Polyvibe's window on Windows (#493), launched for real twice on the same data, in the runner's
# desktop session:
#   1. the sessions a Mac wrote (VibePersistenceTests' fixture) are shown; the window is moved and
#      resized as a person would, then closed as the close button closes it (WM_CLOSE);
#   2. launched again, the window opens at the place and size it was left at, and the selection
#      the layout kept is read back by the new process; WinUI runs in the main STA, and a UI
#      Automation client reading the whole window leaves it alive (#756);
#   3. launched a third time, on a derived copy that brings the archived session back, its menu
#      bar's shortcuts are typed for real (Ctrl+2, Ctrl+1, Alt+Shift+Down, Alt+Shift+Up) and change
#      the session selected; then, that window minimized, Polyvibe
#      is launched a fourth time on the same data: that process leaves at once, and the window that
#      was there comes back (#436); then a copy on another data folder opens its own window beside
#      it, as on the Mac.
# Each run writes what it shows to a report (`POLYVIBE_SHELL_REPORT`) and is screenshotted.
#
# Usage: shell-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeShell -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool MoveWindow(System.IntPtr window, int x, int y, int width, int height, bool repaint);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool GetWindowRect(System.IntPtr window, out RECT rectangle);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool ShowWindow(System.IntPtr window, int command);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool IsIconic(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr GetForegroundWindow();
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
'@
New-Item -ItemType Directory -Force $Output | Out-Null

# The runner's Python, found before the PATH below leaves it out (`shell-unarchive.py`).
$python = (Get-Command python -ErrorAction Stop).Source
# Windows' own folders only on its PATH, as on a machine without Swift.
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"

$data = Join-Path $env:RUNNER_TEMP 'polyvibe-shell-data'
Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
New-Item -ItemType Directory $data | Out-Null
Copy-Item (Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json') `
  (Join-Path $data 'sessions.json')
$env:VIBE_DATA_DIRECTORY = $data

$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$script:failed = $false

function Save-Screenshot([string] $Path) {
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

function Read-Report([string] $Path) {
  try { Get-Content -Raw $Path -ErrorAction Stop | ConvertFrom-Json } catch { $null }
}

# Starts the window and waits for its report to say the sessions are loaded, and for its window.
# Returns the process alone: what it says goes to the host, not into its result.
function Start-Shell([string] $Name) {
  $report = Join-Path $Output "report-$Name.json"
  Remove-Item -Force $report -ErrorAction SilentlyContinue
  $env:POLYVIBE_SHELL_REPORT = $report
  Write-Host "== $Name"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output "run-$Name.log") `
    -RedirectStandardError (Join-Path $Output "run-$Name.err.log")
  # The first launch may install the Windows App Runtime first.
  $deadline = (Get-Date).AddMinutes(4)
  while (-not $process.HasExited -and (Get-Date) -lt $deadline) {
    $content = Read-Report $report
    $process.Refresh()
    if ($content -and $content.loaded -and $process.MainWindowHandle -ne [IntPtr]::Zero) { break }
    Start-Sleep -Milliseconds 200
  }
  if ($process.HasExited -or $process.MainWindowHandle -eq [IntPtr]::Zero) {
    Write-Host "No window with its sessions loaded."
    Save-Screenshot (Join-Path $Output "screenshot-$Name-not-loaded.png")
    Get-Content (Join-Path $Output "run-$Name.log"), (Join-Path $Output "run-$Name.err.log") -Tail 40 -ErrorAction SilentlyContinue | Out-Host
    # Never left behind: the next launch would run beside it, on the same data.
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    $script:failed = $true
    return $null
  }
  $process
}

function Get-Rectangle($Process) {
  $rectangle = New-Object PolyvibeShell.Native+RECT
  [PolyvibeShell.Native]::GetWindowRect($Process.MainWindowHandle, [ref] $rectangle) | Out-Null
  [ordered]@{ x = $rectangle.Left; y = $rectangle.Top
    width = $rectangle.Right - $rectangle.Left; height = $rectangle.Bottom - $rectangle.Top }
}

# Closes the window as its close button does, and waits for the process to end.
function Close-Shell($Process, [string] $Name) {
  $Process.CloseMainWindow() | Out-Null
  if (-not $Process.WaitForExit(30000)) {
    "Still running 30 s after its window was closed: stopped."
    Stop-Process -Id $Process.Id -Force
    $script:failed = $true
  } else {
    "Ended with exit code $($Process.ExitCode)."
  }
  Get-Content (Join-Path $Output "run-$Name.log"), (Join-Path $Output "run-$Name.err.log") -Tail 20 -ErrorAction SilentlyContinue
  Get-Content (Join-Path $Output "report-$Name.json") -ErrorAction SilentlyContinue
}

function Test-That([string] $Description, [scriptblock] $Condition) {
  $holds = $false
  try { $holds = [bool] (& $Condition) } catch { "  ($($_.Exception.Message))" }
  if ($holds) { "OK: $Description" } else { "FAILED: $Description"; $script:failed = $true }
}

function Test-Near([int] $Actual, [int] $Expected) { [Math]::Abs($Actual - $Expected) -le 2 }

$first = $null
$process = Start-Shell 'first'
if ($process) {
  Start-Sleep -Seconds 3
  [PolyvibeShell.Native]::MoveWindow($process.MainWindowHandle, 140, 90, 1000, 700, $true) | Out-Null
  Start-Sleep -Seconds 2
  $moved = Get-Rectangle $process
  "Moved to: $($moved | ConvertTo-Json -Compress)"
  Save-Screenshot (Join-Path $Output 'screenshot-first.png')
  Close-Shell $process 'first'
  $first = Read-Report (Join-Path $Output 'report-first.json')
  Test-That 'the sessions a Mac wrote are shown' {
    $first.sessions -contains 'Persistance hors Mac — données, droits, secrets 🗝️' }
  Test-That 'a session is selected' { $null -ne $first.selected }
  Test-That 'closing the window stops the models before the process ends' { $first.shutDown -eq $true }
  Test-That 'the place and size the window was left at are kept' {
    $frame = $first.savedFrame
    (Test-Near $frame.width $moved.width) -and (Test-Near $frame.height $moved.height) -and
      $null -ne $frame.x -and $null -ne $frame.y }
}

$process = Start-Shell 'second'
if ($process -and $first) {
  Start-Sleep -Seconds 3
  $opened = Get-Rectangle $process
  "Opened at: $($opened | ConvertTo-Json -Compress)"
  Save-Screenshot (Join-Path $Output 'screenshot-second.png')
  # A UI Automation client walking the whole window from outside, as Narrator does (#756): in
  # WinUI's multi-threaded apartment that killed the window a moment later.
  $answer = Join-Path $Output 'uia-descendants.json'
  $client = Start-Process -PassThru -WindowStyle Hidden `
    -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList @(
      '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $PSScriptRoot 'uia-client-windows.ps1'),
      '-Request', 'descendants', '-ProcessId', $process.Id, '-Output', $answer)
  if (-not $client.WaitForExit(90000)) { Stop-Process -Id $client.Id -Force -ErrorAction SilentlyContinue }
  Start-Sleep -Seconds 5
  $uia = if (Test-Path $answer) { Get-Content -Raw $answer | ConvertFrom-Json } else { $null }
  "UI Automation: $($uia | ConvertTo-Json -Compress)"
  Test-That 'a UI Automation client reads the whole window' { $uia.ok -and $uia.count -gt 0 }
  Test-That 'the window survives the UI Automation client' { -not $process.HasExited }
  Close-Shell $process 'second'
  $second = Read-Report (Join-Path $Output 'report-second.json')
  Test-That 'WinUI runs in the main single-threaded apartment (#756)' { $second.apartment -eq 'MainSTA' }
  Test-That 'closing it again stops the models again' { $second.shutDown -eq $true }
  Test-That 'the kept place is read back at the next launch' {
    ($second.restoredFrame | ConvertTo-Json -Compress) -eq ($first.savedFrame | ConvertTo-Json -Compress) }
  Test-That 'the window opens where and as large as it was left' {
    (Test-Near $opened.x $moved.x) -and (Test-Near $opened.y $moved.y) -and
      (Test-Near $opened.width $moved.width) -and (Test-Near $opened.height $moved.height) }
  Test-That 'the selection the layout kept is read back by the next process' {
    $second.storedSelectionAtLaunch -eq $first.selected }
  Test-That 'the same session is selected again' { $second.selected -eq $first.selected }
}

# The fixture shows one session, the other archived: for the shortcuts that go from one to the
# other, a derived copy brings it back, as Unarchive would (`shell-unarchive.py`).
# Redirected by the process itself, as bytes: PowerShell's pipes would re-encode the text.
$sessionsFile = Join-Path $data 'sessions.json'
$unarchive = Start-Process $python -NoNewWindow -Wait -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'shell-unarchive.py') + '"') `
  -RedirectStandardInput $sessionsFile -RedirectStandardOutput "$sessionsFile.derived"
if ($unarchive.ExitCode -ne 0) { throw "shell-unarchive.py failed ($($unarchive.ExitCode))" }
Move-Item -Force "$sessionsFile.derived" $sessionsFile
$process = Start-Shell 'running'
if ($process) {
  Start-Sleep -Seconds 2
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  Start-Sleep -Milliseconds 500
  $runningReport = Join-Path $Output 'report-running.json'
  # Two sessions shown: Ctrl+2 and Ctrl+1 select each, Alt+Shift+Down and Alt+Shift+Up go from
  # one to the next and back, as the report of the selection says.
  # Types the shortcut, then waits for the selection it should give, ten seconds at most: a
  # runner that stalls makes it slower, not wrong.
  function Send-Shortcut([string] $Keys, [string] $Expected) {
    [System.Windows.Forms.SendKeys]::SendWait($Keys)
    $selected = $null
    for ($i = 0; $i -lt 100; $i++) {
      $selected = (Read-Report $runningReport).selected
      if ($selected -eq $Expected) { break }
      Start-Sleep -Milliseconds 100
    }
    $selected
  }
  # The report lists the sessions in the sidebar's order, the one Ctrl+1…9 number.
  $sessions = @((Read-Report $runningReport).sessions)
  # Each shortcut moves the selection, so that none is met before its keys arrive.
  $start = (Read-Report $runningReport).selected
  $second = Send-Shortcut '^2' $sessions[1]
  $first = Send-Shortcut '^1' $sessions[0]
  $next = Send-Shortcut '%+{DOWN}' $sessions[1]
  $previous = Send-Shortcut '%+{UP}' $sessions[0]
  "Shown: $($sessions -join ', '); Ctrl+2: $second; Ctrl+1: $first; Alt+Shift+Down: $next; Alt+Shift+Up: $previous"
  Save-Screenshot (Join-Path $Output 'screenshot-menus.png')
  Test-That 'two sessions are shown' { $sessions.Count -eq 2 }
  Test-That 'the first session shown is selected at first' { $null -ne $start -and $start -eq $sessions[0] }
  Test-That 'Ctrl+2 selects the second session shown' { $null -ne $second -and $second -eq $sessions[1] }
  Test-That 'Ctrl+1 selects the first session shown' { $null -ne $first -and $first -eq $sessions[0] }
  Test-That 'Alt+Shift+Down selects the next' { $null -ne $next -and $next -eq $sessions[1] }
  Test-That 'Alt+Shift+Up selects the previous' { $null -ne $previous -and $previous -eq $sessions[0] }
  $window = $process.MainWindowHandle
  [PolyvibeShell.Native]::ShowWindow($window, 6) | Out-Null  # SW_MINIMIZE
  Start-Sleep -Seconds 1
  Test-That 'the window is minimized before the next launch' { [PolyvibeShell.Native]::IsIconic($window) }
  "== again"
  $again = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output 'run-again.log') `
    -RedirectStandardError (Join-Path $Output 'run-again.err.log')
  # Its handle opened now: a process that ends within the instant would otherwise have no exit
  # code to read.
  $null = $again.Handle
  $left = $again.WaitForExit(30000)
  if (-not $left) { Stop-Process -Id $again.Id -Force }
  Start-Sleep -Seconds 2
  Save-Screenshot (Join-Path $Output 'screenshot-again.png')
  Test-That 'a launch on the same data leaves at once, without an error' { $left -and $again.ExitCode -eq 0 }
  Test-That 'the window already open comes back' { -not [PolyvibeShell.Native]::IsIconic($window) }
  Test-That 'the first process still runs' { -not $process.HasExited }
  # Windows may refuse the foreground to a process the runner started outside a user's input.
  if ([PolyvibeShell.Native]::GetForegroundWindow() -eq $window) {
    'OK: the window already open is in the foreground'
  } else {
    '::warning title=Second launch::The window came back but is not in the foreground.'
  }
  # A copy on a folder of its own runs beside the first, as on the Mac (one application per data
  # folder): its process takes that folder's identifier as its name, WinUIBackend's key, so WinUI
  # does not hand its launch to the first one.
  $other = Join-Path $env:RUNNER_TEMP 'polyvibe-shell-other'
  Remove-Item -Recurse -Force $other -ErrorAction SilentlyContinue
  New-Item -ItemType Directory $other | Out-Null
  $env:VIBE_DATA_DIRECTORY = $other
  $copy = Start-Shell 'other'
  $env:VIBE_DATA_DIRECTORY = $data
  Test-That 'a copy on another data folder opens its own window' {
    $null -ne $copy -and $copy.MainWindowHandle -ne $window }
  Test-That 'the first process still runs beside it' { -not $process.HasExited }
  if ($copy) {
    Close-Shell $copy 'other'
    Test-That 'the copy quits as the first does' { (Read-Report (Join-Path $Output 'report-other.json')).shutDown -eq $true }
  }
  Remove-Item -Recurse -Force $other -ErrorAction SilentlyContinue
  Close-Shell $process 'running'
}

Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
if ($script:failed) { exit 1 }
