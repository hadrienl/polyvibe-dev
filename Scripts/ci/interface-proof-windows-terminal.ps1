# The terminal of the interface proof on Windows (#503): the window opens its Terminal panel,
# Windows PowerShell runs in it on a pseudo console, and the panel is screenshotted, light and dark.
# Git's vim is shown; keys are typed into the window as a person types them, Tab completion
# included; a hundred mebibytes are read through it while the window's longest pause is measured.
# Each run writes the screen's text with its measures; the checks fail the step.
#
# Usage: interface-proof-windows-terminal.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Proof -Name Mouse -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
[DllImport("user32.dll")] public static extern bool GetWindowRect(System.IntPtr window, out RECT rect);
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$script:failed = $false

$scripts = $PSScriptRoot
$bash = 'C:\Program Files\Git\bin\bash.exe'
$vim = 'C:\Program Files\Git\usr\bin\vim.exe'
$python = (Get-Command python).Source
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
"Screen: $($screen.Width) x $($screen.Height)"

# The marker the input prints, computed, so that its echo does not count.
$end = "echo ('POLYVIBE-END-' + 'OK')"

function Save-Screenshot([string] $Path) {
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

function Set-AppTheme([bool] $Light) {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
  New-Item -Force $key -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty $key AppsUseLightTheme ([int] $Light)
}

# Runs the window with its terminal, `ShellInput` typed into the shell; `Keys`, if any, typed into
# the window once the terminal shows, as SendKeys spells them. Says whether it wrote its measures;
# everything else goes to the log.
# `WhileRunning`, if any, runs once the window has the keyboard, after the keys; with `MayFail`, a
# run that writes no measures is reported without failing the step.
function Invoke-Run([string] $Name, [string] $ShellInput, [int] $Wait, [string[]] $Keys = @(),
  [scriptblock] $WhileRunning = $null, [switch] $MayFail) {
  $measures = Join-Path $Output "$Name.json"
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  Write-Host "== $Name"
  $env:POLYVIBE_PROOF_TERMINAL = '1'
  $env:POLYVIBE_PROOF_TERMINAL_MEASURE = $measures
  $env:POLYVIBE_PROOF_TERMINAL_WAIT = "$Wait"
  if ($ShellInput) { $env:POLYVIBE_PROOF_TERMINAL_INPUT = "$ShellInput`r" }
  else { Remove-Item Env:POLYVIBE_PROOF_TERMINAL_INPUT -ErrorAction SilentlyContinue }
  $log = Join-Path $Output "$Name.log"
  $errorLog = Join-Path $Output "$Name.err.log"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError $errorLog
  if ($Keys.Count -gt 0 -or $WhileRunning) {
    $deadline = (Get-Date).AddMinutes(2)
    while (-not $process.HasExited -and (Get-Date) -lt $deadline -and
      -not (Select-String -Path $errorLog -Pattern 'terminal: shown' -Quiet -ErrorAction SilentlyContinue)) {
      Start-Sleep -Milliseconds 100
    }
    # The shell's first prompt, then the window in front and a click in the terminal, as a person
    # gives it the keyboard: 200 pixels in from the window's right edge, or the screen's, halfway
    # down — the Terminal panel. A click rather than UI Automation, which
    # killed this window before #756 (moreSwift/swift-cross-ui#787).
    Start-Sleep -Seconds 5
    $shell = New-Object -ComObject WScript.Shell
    $null = $shell.AppActivate($process.Id)
    Start-Sleep -Milliseconds 500
    $process.Refresh()
    $rect = New-Object Proof.Mouse+RECT
    if ([Proof.Mouse]::GetWindowRect($process.MainWindowHandle, [ref] $rect)) {
      $x = [Math]::Min($rect.Right, $screen.Width) - 200
      $y = [int](([Math]::Max($rect.Top, 0) + [Math]::Min($rect.Bottom, $screen.Height)) / 2)
      Write-Host "Window at $($rect.Left),$($rect.Top) - $($rect.Right),$($rect.Bottom); click at $x,$y"
      [Proof.Mouse]::SetCursorPos($x, $y) | Out-Null
      [Proof.Mouse]::mouse_event(0x2, 0, 0, 0, [System.UIntPtr]::Zero)  # left down
      [Proof.Mouse]::mouse_event(0x4, 0, 0, 0, [System.UIntPtr]::Zero)  # left up
      Start-Sleep -Milliseconds 500
    } else {
      Write-Host "::error title=Terminal (#503)::${Name}: the window was not found."
      $script:failed = $true
    }
    foreach ($line in $Keys) {
      [System.Windows.Forms.SendKeys]::SendWait($line)
      Start-Sleep -Seconds 2
    }
    if ($WhileRunning) { & $WhileRunning $process }
  }
  $deadline = (Get-Date).AddSeconds($Wait + 120)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  Start-Sleep -Seconds 1
  Save-Screenshot (Join-Path $Output "$Name.png")
  if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Get-Content $log, $errorLog -Tail 20 -ErrorAction SilentlyContinue | Out-Host
  if (-not (Test-Path $measures)) {
    # The start of the log too: a loop fills its end (#744).
    Write-Host "-- start of $Name's log"
    Get-Content $errorLog -TotalCount 60 -ErrorAction SilentlyContinue | Out-Host
    if ($process.HasExited) { Write-Host ("$Name exited with 0x{0:X8}." -f $process.ExitCode) }
    if ($MayFail) {
      Write-Host "::warning title=Terminal::$Name wrote no measures."
    } else {
      Write-Host "::error title=Terminal (#503)::$Name wrote no measures."
      $script:failed = $true
    }
    return $false
  }
  return $true
}

# Checks a run's measures: script blocks over `$m`, the measures, and `$screen`, its text.
function Test-Run([string] $Name, [scriptblock[]] $Checks) {
  $m = Get-Content -Raw (Join-Path $Output "$Name.json") | ConvertFrom-Json
  $screen = $m.screen -join "`n"
  $m | Select-Object * -ExcludeProperty screen | ConvertTo-Json -Compress
  foreach ($check in $Checks) {
    # A check that throws (a measure missing) fails as the others do, without stopping the step.
    $passed = $false
    try { $passed = [bool](& $check) } catch { "${Name}: $($_.Exception.Message)" }
    if (-not $passed) {
      "::error title=Terminal (#503)::${Name}: $check"
      $script:failed = $true
    }
  }
}

$sampleChecks = @(
  { $m.reason -eq 'marker' },
  { $screen.Contains('|abcd|efgh|ijkl|') },
  { $screen.Contains([regex]::Unescape('|\u6f22\u5b57|\u304b\u306a|\ud55c\uae00|')) },
  { $screen.Contains('POLYVIBE-END-OK') }
)
$sample = "cls; & '$bash' '$(($scripts -replace '\\', '/'))/terminal-sample.sh'; $end"

Set-AppTheme $true
if (Invoke-Run 'windows-light' $sample 60) {
  Test-Run 'windows-light' ($sampleChecks + { $m.background -eq '#ffffff' })
}
Set-AppTheme $false
if (Invoke-Run 'windows-dark' $sample 60) {
  Test-Run 'windows-dark' ($sampleChecks + { $m.background -eq '#1e1e1e' })
}
Set-AppTheme $true

# vim prints no marker: its screen is taken once it shows the last line checked, which the typed
# command does not hold. A fixed delay took the screen before a slow start of vim had drawn it.
# From the script's folder, the file's name short: a message wider than the screen makes vim ask
# for Enter.
$vimInput = "cd '$scripts'; & '$vim' -u NONE -c 'syntax on' interface-proof-linux-terminal.sh"
$env:POLYVIBE_PROOF_TERMINAL_END = 'set -u'
$vimShown = Invoke-Run 'windows-vim' $vimInput 60
Remove-Item Env:POLYVIBE_PROOF_TERMINAL_END
if ($vimShown) {
  Test-Run 'windows-vim' @(
    { $m.reason -eq 'marker' },
    { $screen.Contains('#!/usr/bin/env bash') },
    { $screen.Contains('set -u') }
  )
}

# Keys typed into the window: Tab completes a path, which must not move the focus away, then a
# computed line and the marker. A path, not a command: Windows PowerShell's first completion of a
# command reads every module of the runner, for longer than the run. SendKeys spells ( ) as
# {(} {)}.
$keys = @(
  'cd C:\Windows\System32\drivers\et{TAB}{ENTER}',
  'echo typed-${(}6*7{)}; echo ${(}''POLYVIBE-END-'' {+} ''OK''{)}{ENTER}'
)
if (Invoke-Run 'windows-keys' '' 90 $keys) {
  Test-Run 'windows-keys' @(
    { $m.reason -eq 'marker' },
    { $screen.Contains('drivers\etc>') },
    { $screen.Contains('typed-42') }
  )
}

# The terminal's text as UI Automation reads it (#744), in the process: the text pattern asked of
# the terminal's peer through XAML, then read through its COM interfaces — the document and the
# caret's line — while the shell writes a line a few seconds after the start.
$late = "cls; Start-Sleep 4; echo ('POLYVIBE-A11Y-' + 'LATE'); Start-Sleep 2; $end"
$env:POLYVIBE_PROOF_TERMINAL_UIA = '1'
if (Invoke-Run 'windows-uia' $late 40) {
  Test-Run 'windows-uia' @(
    { $m.reason -eq 'marker' },
    { $m.uiaTextPattern -eq $true },
    { $m.uiaStatus -eq 0 },
    { ($m.uiaDocumentLastLines -join "`n").Contains('POLYVIBE-A11Y-LATE') },
    # The caret's line read through the pattern is the one the Mac's text has at the cursor.
    { $null -ne $m.uiaExpectedCaretLine -and "$($m.uiaCaretLine)".TrimEnd("`r", "`n") -eq "$($m.uiaExpectedCaretLine)" },
    { (@($m.uiaLastAnnouncements) -join "`n").Contains('POLYVIBE-A11Y-LATE') },
    { $m.uiaTextProviderIIDMatchesXAML -eq $true }
  )
}

# A client of UI Automation outside the process, as Narrator is: the element that has the keyboard
# and its text pattern — or, if the keyboard is elsewhere, the terminal's element found in the
# window — then a walk of the tree. In swift-winui's multi-threaded apartment either killed the
# window (moreSwift/swift-cross-ui#787); in the single-threaded one the application now starts
# (#756) both must leave it alive and the terminal's text must be read.
$uiaClient = {
  param($process)
  $result = [ordered]@{}
  try {
    Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
    Start-Sleep -Seconds 6
    $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
    $result.focusedClass = $focused.Current.ClassName
    $result.controlType = $focused.Current.ControlType.ProgrammaticName
    $pattern = $null
    if (-not $focused.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref] $pattern)) {
      $terminal = [System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle).FindFirst(
        [System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition (
          [System.Windows.Automation.AutomationElement]::ClassNameProperty, 'PolyvibeTerminal')))
      if ($terminal) {
        $result.foundInWindow = $true
        $null = $terminal.TryGetCurrentPattern([System.Windows.Automation.TextPattern]::Pattern, [ref] $pattern)
      }
    }
    if ($pattern) {
      $document = $pattern.DocumentRange.GetText(-1)
      $result.documentHasMarker = $document.Contains('POLYVIBE-A11Y-LATE')
      $line = $pattern.GetSelection()[0]
      $line.ExpandToEnclosingUnit([System.Windows.Automation.Text.TextUnit]::Line)
      $result.caretLine = $line.GetText(-1)
    } else {
      $result.textPattern = $false
    }
  } catch {
    $result.error = "$_"
  }
  Start-Sleep -Seconds 1
  $process.Refresh()
  $result.windowAlive = -not $process.HasExited
  # Then the walk of the whole tree a screen reader makes next, as #787 reports it.
  if ($result.windowAlive) {
    try {
      $window = [System.Windows.Automation.AutomationElement]::FromHandle($process.MainWindowHandle)
      $result.walkElements = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,
        [System.Windows.Automation.Condition]::TrueCondition).Count
    } catch {
      $result.walkError = $_.Exception.Message
    }
    Start-Sleep -Seconds 3
    $process.Refresh()
    $result.aliveAfterWalk = -not $process.HasExited
  }
  if ($process.HasExited) { $result.exitCode = '0x{0:X8}' -f $process.ExitCode }
  $json = $result | ConvertTo-Json -Compress
  Set-Content -Path (Join-Path $Output 'uia-client.json') -Value $json
  Write-Host "UI Automation client: $json"
}
$clientInput = "cls; echo ('POLYVIBE-A11Y-' + 'LATE'); Start-Sleep 12; $end"
$null = Invoke-Run 'windows-uia-client' $clientInput 40 -WhileRunning $uiaClient -MayFail
$client = Get-Content -Raw (Join-Path $Output 'uia-client.json') -ErrorAction SilentlyContinue |
  ConvertFrom-Json
if (-not $client -or -not $client.windowAlive -or -not $client.aliveAfterWalk -or -not $client.documentHasMarker) {
  Write-Host "::error title=Terminal text (#744, #756)::A UI Automation client outside the process could not read the terminal: $($client | ConvertTo-Json -Compress)."
  $script:failed = $true
}
Remove-Item Env:POLYVIBE_PROOF_TERMINAL_UIA -ErrorAction SilentlyContinue

# A hundred mebibytes written by a program straight to the console, 8 KiB at a time (#763).
# `cmd /c type` of a file, used before, writes a line at a time: the console takes it at about
# 1 MiB/s whatever reads it (measured on the runner, conhost and OpenConsole alike), so it measured
# `type` and not the terminal.
$flood = Join-Path $scripts 'terminal-flood.py'
$floodInput = "cls; $python $flood 104857600; $end"
if (Invoke-Run 'windows-flood' $floodInput 900) {
  Test-Run 'windows-flood' @(
    { $m.reason -eq 'marker' },
    # The whole file reached the view: shown, or dropped by the backlog's limit if it ever had to.
    { $m.floodBytes + $m.droppedBytes -ge 104857600 },
    { $m.longestMainLoopGapSeconds -lt 1 },
    # Regressions of the view (#763), with room for a slow runner: measured 0.3 s of frames
    # (Swift and XAML) and 38 elements made for the flood, against 2.9 s and 42 871 before.
    { $null -ne $m.xamlFrameSeconds -and $m.totalFrameSeconds + $m.xamlFrameSeconds -lt 1.5 },
    { $null -ne $m.elementsMade -and $m.elementsMade -lt 1000 }
  )
}

# The view's own speed (#763): the same lines made in the process, no pseudo console between.
$env:POLYVIBE_PROOF_TERMINAL_SYNTHETIC = '104857600'
if (Invoke-Run 'windows-synthetic' '' 900) {
  Test-Run 'windows-synthetic' @(
    { $m.reason -eq 'marker' },
    { $m.synthetic -eq $true },
    { $m.floodBytes + $m.droppedBytes -ge 104857600 },
    { $m.longestMainLoopGapSeconds -lt 1 },
    # Measured 27.8 MiB/s (19.8 before), SwiftTerm's reading most of it: a floor, not a target.
    { $m.floodMebibytesPerSecond -ge 8 }
  )
}
Remove-Item Env:POLYVIBE_PROOF_TERMINAL_SYNTHETIC -ErrorAction SilentlyContinue

# The window's edge dragged in and out (#763), the history full: 30 steps of 8 pixels each way,
# one every 16 ms. The grid must fit the view once the drag is over.
$env:POLYVIBE_PROOF_TERMINAL_RESIZE = '30'
$history = "cls; 1..12000 | % { `"`$_ lorem ipsum dolor sit amet consectetur adipiscing elit`" }; $end"
if (Invoke-Run 'windows-resize' $history 180) {
  Test-Run 'windows-resize' @(
    { $m.reason -eq 'marker' },
    { $m.resizeSteps -eq 60 },
    { $m.resizeGridChanges -gt 0 },
    { $m.resizeGridFits -eq $true }
  )
}
Remove-Item Env:POLYVIBE_PROOF_TERMINAL_RESIZE -ErrorAction SilentlyContinue

# 125 %, 150 % and 200 % (#763), as far as the runner lets its screen change: a larger mode of
# the virtual display, then the scale as Settings sets it (SPI_SETLOGICALDPIOVERRIDE, relative to
# the recommended 100 %). The sample is run at each; what the window got is its `scale`. Reported,
# never failing the step: the runner may refuse either.
Add-Type -Namespace Proof -Name Display -MemberDefinition @'
[StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
public struct DEVMODE {
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
  public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra;
  public int dmFields; public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation;
  public int dmDisplayFixedOutput; public short dmColor; public short dmDuplex; public short dmYResolution;
  public short dmTTOption; public short dmCollate;
  [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
  public short dmLogPixels; public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight;
  public int dmDisplayFlags; public int dmDisplayFrequency; public int dmICMMethod; public int dmICMIntent;
  public int dmMediaType; public int dmDitherType; public int dmReserved1; public int dmReserved2;
  public int dmPanningWidth; public int dmPanningHeight;
}
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool EnumDisplaySettings(string device, int mode, ref DEVMODE dm);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int ChangeDisplaySettings(ref DEVMODE dm, int flags);
[DllImport("user32.dll")] public static extern bool SystemParametersInfo(uint action, uint param, System.IntPtr value, uint update);
'@
function New-DevMode {
  $mode = New-Object Proof.Display+DEVMODE
  $mode.dmSize = [System.Runtime.InteropServices.Marshal]::SizeOf($mode)
  $mode
}
$modes = @()
for ($index = 0; ; $index++) {
  $mode = New-DevMode
  if (-not [Proof.Display]::EnumDisplaySettings($null, $index, [ref] $mode)) { break }
  $modes += [pscustomobject]@{ Width = $mode.dmPelsWidth; Height = $mode.dmPelsHeight }
}
$sizes = $modes | Sort-Object Width, Height -Unique
"Display modes: $(($sizes | ForEach-Object { "$($_.Width)x$($_.Height)" }) -join ', ')"
$largest = $sizes | Sort-Object { $_.Width * $_.Height } | Select-Object -Last 1
$original = New-DevMode
$null = [Proof.Display]::EnumDisplaySettings($null, -1, [ref] $original)
if ($largest -and $largest.Width -gt $original.dmPelsWidth) {
  $wanted = New-DevMode
  $wanted.dmPelsWidth = $largest.Width
  $wanted.dmPelsHeight = $largest.Height
  $wanted.dmFields = 0x80000 -bor 0x100000  # DM_PELSWIDTH | DM_PELSHEIGHT
  "Display set to $($largest.Width)x$($largest.Height): $([Proof.Display]::ChangeDisplaySettings([ref] $wanted, 0))"
}
$scaled = @()
foreach ($scale in @(125, 150, 200)) {
  # 100, 125, 150, 175, 200 %: steps of the override from the recommended scale.
  $step = ($scale - 100) / 25
  $set = [Proof.Display]::SystemParametersInfo(0x9F, [uint32] $step, [System.IntPtr]::Zero, 1)
  "Scale ${scale} %: set $set"
  Start-Sleep -Seconds 3
  $name = "windows-scale-$scale"
  if (Invoke-Run $name $sample 60 -MayFail) {
    $m = Get-Content -Raw (Join-Path $Output "$name.json") | ConvertFrom-Json
    $text = $m.screen -join "`n"
    $shown = $text.Contains('|abcd|efgh|ijkl|') -and $text.Contains('POLYVIBE-END-OK')
    $scaled += "${scale} %: the window's scale $($m.scale), $($m.columns) x $($m.rows), sample shown $shown"
    # Windows caps the scale by the screen's size: what the window got is reported, a sample
    # drawn wrong is not.
    if (-not $shown) {
      Write-Host "::warning title=Terminal scale (#763)::$name : the window's scale $($m.scale), sample not shown."
    }
  }
}
$null = [Proof.Display]::SystemParametersInfo(0x9F, 0, [System.IntPtr]::Zero, 1)
$null = [Proof.Display]::ChangeDisplaySettings([ref] $original, 0)
$scaled | Out-Host

# The figures of #763, side by side.
foreach ($name in @('windows-flood', 'windows-synthetic', 'windows-resize')) {
  $path = Join-Path $Output "$name.json"
  if (-not (Test-Path $path)) { continue }
  $m = Get-Content -Raw $path | ConvertFrom-Json
  "{0}: {1:N2} MiB/s, {2:N1} s; frames {3} ({4:N1} s), XAML frames {5} ({6:N1} s), feed {7:N1} s, behind {8:N1} s, throttled {9:N1} s, rows built {10}, elements {11}" -f $name,
    $m.floodMebibytesPerSecond, $m.floodSeconds, $m.frames, $m.totalFrameSeconds, $m.xamlFrames,
    $m.xamlFrameSeconds, $m.totalSliceSeconds, $m.behindSeconds, $m.throttledSeconds, $m.rowsBuilt,
    $m.elementsMade
  if ($m.resizeSteps) {
    "  resize: {0} steps in {1:N2} s, longest step {2:N0} ms; size events {3}, grid changes {4} ({5:N2} s), frames {6} ({7:N2} s), XAML {8:N2} s, rows built {9}, fits {10}" -f $m.resizeSteps,
      $m.resizeSeconds, ($m.resizeLongestStepGapSeconds * 1000), $m.resizeSizeEvents,
      $m.resizeGridChanges, $m.resizeRegridSeconds, $m.resizeFrames, $m.resizeFrameSeconds,
      $m.resizeXamlFrameSeconds, $m.resizeRowsBuilt, $m.resizeGridFits
  }
}

if ($script:failed) { exit 1 }
