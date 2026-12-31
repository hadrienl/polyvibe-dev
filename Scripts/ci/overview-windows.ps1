# The overview beside the conversation (#903), in French, in Windows' light then dark: clicked,
# dragged, scrolled and walked through with the keyboard for real, a bookmark set and the moments gone
# through with their shortcuts, the setting that hides it, the system's scroll bar then back. The state
# is read from `CreationProof`'s report; the screenshots are for a person to judge.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -Namespace PolyvibeOverview -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern void mouse_event(uint flags, uint x, uint y, int data, System.UIntPtr extra);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr SendMessageTimeout(System.IntPtr window, uint message, System.IntPtr wparam, string lparam, uint flags, uint timeout, out System.IntPtr result);
'@
[PolyvibeOverview.Native]::SetProcessDPIAware() | Out-Null
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$work = Join-Path $env:RUNNER_TEMP ("overview-" + [guid]::NewGuid())
$project = Join-Path $work 'project'
New-Item -ItemType Directory $project | Out-Null
$python = (Get-Command python -ErrorAction Stop).Source
$themes = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
$light = (Get-ItemProperty $themes -Name AppsUseLightTheme -ErrorAction SilentlyContinue).AppsUseLightTheme
$process = $null
$reportPath = $null
$mode = $null

function Save-Screen([string] $Name) {
  Start-Sleep -Milliseconds 800
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "overview-windows-$Name-$mode.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Get-Report { Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json }
# Waits for the report `$r` and its overview `$o` to meet `$Condition`; gives the overview back.
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 20) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { throw "FAILED: the application ended, exit code 0x$('{0:X8}' -f $process.ExitCode) ($What)" }
    try {
      $r = Get-Report
      if (& $Condition $r $r.overview) { Write-Host "OK: $What"; return $r.overview }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 100
  }
  Save-Screen 'failed'
  try { Write-Host (ConvertTo-Json (Get-Report).overview -Compress) } catch { Write-Host 'No report to show' }
  throw "FAILED: $What"
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
  Start-Sleep -Milliseconds 600
}
function Send([string] $Keys) { [System.Windows.Forms.SendKeys]::SendWait($Keys) }
# Over the overview: from its left, and as a part of its height.
function Move-Pointer([double] $X, [double] $Part) {
  $o = (Get-Report).overview
  Move-Screen ($o.area[0] + $X) ($o.area[1] + ($o.area[3] - $o.area[1]) * $Part)
}
# The overview in the report; nothing while the report is being replaced: it is read again.
function Read-Overview { try { (Get-Report).overview } catch { $null } }
function Test-SamePlace([object[]] $One, [object[]] $Other) {
  $One.Count -eq 2 -and $Other.Count -eq 2 -and
  [Math]::Abs($One[0] - $Other[0]) -lt 2 -and [Math]::Abs($One[1] - $Other[1]) -lt 2
}
# The overview once the pointer was sent there, moved a little first when it is sent again; nothing when it
# cannot be: a place out of the screen is looked for again.
function Read-OverviewUnder([object[]] $Point, [bool] $Again) {
  try {
    if ($Again) { Move-Screen ($Point[0] + 4) $Point[1] }
    Move-Screen $Point[0] $Point[1]
    Start-Sleep -Milliseconds 700
    (Get-Report).overview
  } catch { $null }
}
# Why the pointer is not there yet: where it is and what is under it, beside what the report says.
function Show-Pointer([string] $Place, [int] $Try, [object[]] $Point, $Now, [string] $Hovered) {
  $cursor = [System.Windows.Forms.Cursor]::Position
  $under = try {
    $found = [System.Windows.Automation.AutomationElement]::FromPoint(
      (New-Object System.Windows.Point $cursor.X, $cursor.Y)).Current
    "$($found.ClassName) '$($found.Name)' of process $($found.ProcessId)"
  } catch { 'unknown' }
  $hover = if ($Hovered -and $Now) { $Now.$Hovered } else { 'not read' }
  $run = if ($Now) { $Now.canRun } else { 'not read' }
  Write-Host "$Place, try ${Try}: sent to $Point, now at $($Now.$Place), pointer at $cursor over $under (Polyvibe is $($process.Id)), hovered: $hover, can run: $run"
}
# Seen from the run's page too: a button slow to be there or to be enabled is worth a look.
function Show-SlowPointer([string] $Place, [int] $Try) {
  Write-Host "::warning title=overview-windows (${mode})::The pointer got to $Place at try $Try"
}
# Over what the report places there, in the screen's pixels: the report is written four times a second,
# and a message that arrives moves what it places. The pointer is there once the place read again is the
# same and, with `$Hovered`, once the application says the pointer is over it. Moved again until then; what
# went wrong is said, and nothing is clicked here.
function Move-To([string] $Place, [string] $Hovered = '') {
  foreach ($try in 1..10) {
    if ($process.HasExited) { throw "FAILED: the application ended, exit code 0x$('{0:X8}' -f $process.ExitCode) (the pointer sent to $Place)" }
    $point = @((Read-Overview).$Place)
    $now = if ($point.Count -eq 2) { Read-OverviewUnder $point ($try -gt 1) }
    if ((Test-SamePlace $point @($now.$Place)) -and (-not $Hovered -or $now.$Hovered)) {
      if ($try -gt 1) { Show-SlowPointer $Place $try }
      return
    }
    Show-Pointer $Place $try $point $now $Hovered
    Start-Sleep -Milliseconds 300
  }
  Save-Screen 'failed'
  throw "FAILED: the pointer does not get to $Place"
}
function Move-Screen([double] $X, [double] $Y) {
  # Injected as a mouse sends it: `SetCursorPos` moves the cursor, and the page is told nothing.
  $screen = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $across = [int][Math]::Ceiling(([int]$X - $screen.X) * 65536 / $screen.Width)
  $down = [int][Math]::Ceiling(([int]$Y - $screen.Y) * 65536 / $screen.Height)
  # Moved, absolute, over every screen.
  [PolyvibeOverview.Native]::mouse_event(0xC001, $across, $down, 0, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 300
}
function Send-Mouse([uint32] $Flags, [int] $Data = 0) {
  [PolyvibeOverview.Native]::mouse_event($Flags, 0, 0, $Data, [UIntPtr]::Zero)
  Start-Sleep -Milliseconds 60
}
# Whether the frame is centred there, a part of the overview's height.
function Test-Framed($Overview, [double] $Part) {
  [Math]::Abs($Overview.frame[0] + $Overview.frame[1] / 2 - $Part * $Overview.height) -lt 8
}
function Send-Click { Send-Mouse 2; Send-Mouse 4 }

function Test-Overview {
  $env:VIBE_DATA_DIRECTORY = Join-Path $work "data-$mode"
  $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY = Join-Path $work "transcripts-$mode"
  New-Item -ItemType Directory $env:VIBE_DATA_DIRECTORY, $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY | Out-Null
  $made = Start-Process $python -NoNewWindow -Wait -PassThru `
    -ArgumentList ('"' + (Join-Path $PSScriptRoot 'overview_conversation.py') + '"'), '300' `
    -RedirectStandardOutput (Join-Path $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY 'mock-overview.jsonl')
  if ($made.ExitCode -ne 0) { throw 'The conversation was not written' }
  $script:reportPath = Join-Path $work "report-$mode.json"
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $script:process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output "app-$mode.log") -RedirectStandardError (Join-Path $Output "app-$mode.err.log")
  $null = $process.Handle
  $null = Expect 'the window is there' { param($r) $r.sessions -eq 0 } 120
  Start-Sleep -Seconds 1
  $process.Refresh()
  [PolyvibeOverview.Native]::SetForegroundWindow($process.MainWindowHandle) | Out-Null
  $null = Expect 'Polyvibe is in front' { param($r) $r.active }
  Send '^+n'
  $null = Expect 'a draft' { param($r) $r.stage -eq 'draft' -and $r.promptFocused }
  Ask "folder $project"
  Send 'Panier'
  $null = Expect 'the session can be created' { param($r) $r.prompt -eq 'Panier' -and $r.canCreate }
  Send '{ENTER}'
  $null = Expect 'the session is created' {
    param($r) $r.stage -eq 'none' -and $r.running -contains 'Panier' -and $r.composerReady }
  $null = Expect 'the overview is beside the conversation, framed at its end, the scroll bar gone' {
    param($r, $o) $o.shown -and $o.progress -gt 99 -and $o.frame.Count -eq 2 -and $o.icons.Count -gt 5 -and -not $o.scrollBar }
  Save-Screen 'end'

  # The days, the command to run and the way back to the end (#913).
  $null = Expect 'the days are named, and nothing leads to the end one is at' {
    param($r, $o) $o.days -ge 1 -and $o.unseen -eq -1 -and $o.canRun -and $o.runPoint.Count -eq 2 -and $o.commands -eq 0 }
  Move-To 'runPoint' 'runHovered'
  Save-Screen 'run'
  # Looked at again: the capture takes a second, in which a message can move the button.
  Move-To 'runPoint' 'runHovered'
  Send-Click
  $null = Expect 'a click runs the command in the session, once' { param($r, $o) $o.commands -eq 1 }
  $null = Expect 'read at its end, the page follows it' { param($r, $o) $o.unseen -eq -1 -and $o.progress -gt 99 }
  Move-Pointer -300 0.5
  1..6 | ForEach-Object { Send-Mouse 0x0800 120 }
  $null = Expect 'scrolled up, an arrow leads back to the end' { param($r, $o) $o.unseen -eq 0 -and $o.wayToEndPoint.Count -eq 2 }
  Save-Screen 'arrow'
  $more = Join-Path $work "more-$mode.jsonl"
  $made = Start-Process $python -NoNewWindow -Wait -PassThru -RedirectStandardOutput $more `
    -ArgumentList ('"' + (Join-Path $PSScriptRoot 'overview_conversation.py') + '"'), 'more', '3'
  if ($made.ExitCode -ne 0) { throw 'The messages that arrive were not written' }
  [System.IO.File]::AppendAllText(
    (Join-Path $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY 'mock-overview.jsonl'),
    [System.IO.File]::ReadAllText($more))
  $null = Expect 'it counts the messages that arrive' { param($r, $o) $o.unseen -eq 3 }
  Save-Screen 'counter'
  Move-To 'wayToEndPoint' 'wayToEndHovered'
  Send-Click
  $null = Expect 'a click goes back to the end, and the button goes' {
    param($r, $o) $o.unseen -eq -1 -and $o.progress -gt 99 -and $o.commands -eq 1 }
  Save-Screen 'back'

  # An image pasted, a table, and a bookmark on a passage of a message (#913).
  $made = Start-Process $python -NoNewWindow -Wait -PassThru -RedirectStandardOutput $more `
    -ArgumentList ('"' + (Join-Path $PSScriptRoot 'overview_conversation.py') + '"'), 'picture'
  if ($made.ExitCode -ne 0) { throw 'The message with an image was not written' }
  [System.IO.File]::AppendAllText(
    (Join-Path $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY 'mock-overview.jsonl'),
    [System.IO.File]::ReadAllText($more))
  $null = Expect 'the image is shown, the page at its end' {
    param($r, $o) $o.pictures -eq 1 -and $o.progress -gt 99 -and $o.passagePoint.Count -eq 2 -and
    $o.passagePoint[1] -gt $o.area[1] -and $o.passagePoint[1] -lt $o.area[3] }
  Save-Screen 'picture'
  Move-To 'passagePoint'
  Save-Screen 'offer'
  Move-To 'passagePoint'
  Send-Click
  $null = Expect 'a click beside the last passage marks it, not the message' {
    param($r, $o) $o.bookmarks -eq 1 -and $o.marked.Count -eq 1 -and $o.marked[0] -gt 0 }
  Save-Screen 'passage'
  $point = (Get-Report).overview.passagePoint
  Move-Screen ($point[0] + 60) $point[1]
  Send-Mouse 8
  Send-Mouse 16
  Save-Screen 'menu'
  Send '{ESC}'
  Move-To 'passagePoint'
  Send-Click
  $null = Expect 'a second click takes it away' { param($r, $o) $o.bookmarks -eq 0 -and $o.marked.Count -eq 0 }
  Ask 'focus composer'

  # The older messages are drawn closer: the middle of the drawing is not that of the conversation.
  Move-Pointer 40 0.1
  Send-Click
  $null = Expect 'a click far up goes there, the messages around it written' { param($r, $o) (Test-Framed $o 0.1) -and -not $o.atEnd }
  Move-Pointer 40 0.5
  Send-Click
  $null = Expect 'a click in the middle goes there' { param($r, $o) (Test-Framed $o 0.5) -and $o.progress -lt 99 }
  Save-Screen 'middle'
  Send-Mouse 2
  foreach ($part in 0.4, 0.3, 0.2, 0.1, 0.05, 0) { Move-Pointer 40 $part }
  $null = Expect 'dragged up, the frame reaches the first message' { param($r, $o) $o.progress -eq 0 }
  Send-Mouse 4
  1..5 | ForEach-Object { Send-Mouse 0x0800 -120 }
  $null = Expect 'the wheel over it scrolls the messages' { param($r, $o) $o.progress -gt 0 -and $o.progress -lt 20 }

  Ask 'overview focus'
  $null = Expect 'it takes the keyboard' { param($r, $o) $o.focused }
  $focused = [System.Windows.Automation.AutomationElement]::FocusedElement
  $range = $focused.GetCurrentPattern([System.Windows.Automation.RangeValuePattern]::Pattern)
  Write-Host "To Narrator: '$($focused.Current.Name)', $($focused.Current.LocalizedControlType), $($range.Current.Value) of $($range.Current.Maximum)"
  if (-not $focused.Current.Name) { throw 'FAILED: the overview has no name for a screen reader' }
  Send '{END}'
  $null = Expect 'End goes to the last message' { param($r, $o) $o.progress -gt 99 -and $o.atEnd }
  Start-Sleep -Milliseconds 500
  $last = (Get-Report).overview.progress
  Send '{PGUP}'
  $null = Expect 'Page Up goes back a page' { param($r, $o) $o.progress -lt $last -and $o.progress -gt $last - 5 }
  Send '{HOME}'
  $null = Expect 'Home goes to the first message' { param($r, $o) $o.progress -eq 0 }
  Save-Screen 'keyboard'
  $range.SetValue(50)
  $null = Expect 'a value a screen reader sets goes there' { param($r, $o) $o.progress -gt 40 -and $o.progress -lt 60 }

  Ask 'focus composer'
  Move-Pointer 40 0.3
  Send-Click
  $before = Expect 'a click brings a message up' { param($r, $o) Test-Framed $o 0.3 }
  Send '^+b'
  $null = Expect 'Ctrl+Shift+B sets a bookmark, and says so' {
    param($r, $o) $o.bookmarks -eq 1 -and $o.drawings -gt $before.drawings -and $r.announced }
  $said = (Get-Report).announced
  Write-Host "Said: $said"
  if ($said -ne "Signet ajout$([char]0xE9)") { throw "FAILED: Polyvibe is not in French: '$said'" }
  # The next one may be the bookmark, in the message at the top: the one after is in another.
  Send '%+j'
  $null = Expect 'Alt+Shift+J brings the next moment up, lights it, and says it' {
    param($r, $o) $o.lit -and $r.announced.Contains([string][char]0xB7) }
  Start-Sleep -Seconds 1
  $set = (Get-Report).overview
  Send '%+j'
  $null = Expect 'Alt+Shift+J again goes on to another message' {
    param($r, $o) $o.top -ne $set.top -and $o.lit -and $r.announced.Contains([string][char]0xB7) }
  Send '%+k'
  $o = Expect 'Alt+Shift+K comes back' { param($r, $o) $o.top -eq $set.top }
  # Off the overview: the moments under the pointer would hide the message.
  Move-Pointer -300 0.5
  $null = Expect 'no moments away from the overview' { param($r, $o) $o.previews -eq 0 }
  Save-Screen 'bookmark'
  $scale = ($o.area[3] - $o.area[1]) / $o.height
  Move-Pointer (9 * $scale) ($o.icons[[int][Math]::Floor($o.icons.Count / 2)] / $o.height)
  $null = Expect 'the pointer on an icon shows its moments' { param($r, $o) $o.previews -gt 0 }
  Save-Screen 'preview'
  Move-Pointer -300 0.5
  $o = Expect 'and hides them as it leaves' { param($r, $o) $o.previews -eq 0 }
  Move-Pointer (40 * $scale) (-14 / $o.height)
  Send-Click
  $null = Expect 'the menu over it has the kinds of moments' { param($r, $o) $o.kinds -ge 4 }
  Save-Screen 'kinds'
  Send '{ESC}'

  $before = (Get-Report).overview
  Ask 'overview off'
  $null = Expect 'hidden by its setting, the scroll bar is back' { param($r, $o) -not $o.shown -and $o.scrollBar }
  Save-Screen 'hidden'
  Ask 'overview on'
  $null = Expect 'shown again, the bookmark kept' { param($r, $o) $o.shown -and -not $o.scrollBar -and $o.bookmarks -eq 1 }
  $null = Expect "the reader's place kept too" { param($r, $o) $o.top -eq $before.top }
  Ask 'size 860x600'
  Start-Sleep -Seconds 1
  $null = Expect 'in a narrow window it is still there' { param($r, $o) $o.shown -and ($o.area[2] - $o.area[0]) -ge 50 }
  Save-Screen 'narrow'
  $before = (Get-Report).overview
  Ask 'sample 2000'
  $o = Expect '2,000 messages are drawn without holding the window' { param($r, $o) $o.shown -and $o.blocks -gt 1000 -and $o.drawings -gt $before.drawings -and $o.slowestDrawing -lt 100 }
  Write-Host "The longest drawing took $($o.slowestDrawing) ms"
  Stop-Process -Id $process.Id -Force
  $process.WaitForExit()
}

# Beside the screenshots, so that both are read before the job is over.
Start-Transcript (Join-Path $Output 'journey.log') | Out-Null
try {
  if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { Set-DisplayResolution -Width 1920 -Height 1080 -Force }
  # The languages of a runner cannot be changed: in a copy, its English is replaced, as
  # `look-windows.ps1` does.
  $french = Join-Path $work 'Polyvibe-fr'
  Copy-Item -Recurse (Split-Path $Executable) $french
  Get-ChildItem $french -Filter 'Vibe*.fr.json' | ForEach-Object {
    Copy-Item -Force $_.FullName ($_.FullName -replace '\.fr\.json$', '.en.json')
  }
  $Executable = Join-Path $french (Split-Path -Leaf $Executable)
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold --session-id mock-overview'
  New-Item -Path $themes -Force | Out-Null
  foreach ($mode in 'light', 'dark') {
    Set-ItemProperty $themes AppsUseLightTheme ([int]($mode -eq 'light')) -Type DWord
    $result = [IntPtr]::Zero
    [PolyvibeOverview.Native]::SendMessageTimeout([IntPtr]0xffff, 0x001a, [IntPtr]::Zero, 'ImmersiveColorSet', 2, 2000, [ref]$result) | Out-Null
    Write-Host "In ${mode}:"
    Test-Overview
  }
} catch {
  Write-Host $_
  throw
} finally {
  Stop-Transcript | Out-Null
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
  if ($null -ne $light) { Set-ItemProperty $themes AppsUseLightTheme $light -Type DWord } else { Remove-ItemProperty $themes AppsUseLightTheme -ErrorAction SilentlyContinue }
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR, Env:VIBE_MOCK_TRANSCRIPT_DIRECTORY -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
