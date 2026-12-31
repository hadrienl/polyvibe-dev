# A session created in the real window (#497), over 500 sessions: real keys and clicks, the state
# read from `CreationProof`'s report. Two sessions of the mock agent are created from a real folder,
# the first is found with Open Quickly and its request answered from the palette, then from the
# floating panel while another application has the keyboard. The system's folder picker is the only
# step answered for the user: it is a window of Windows.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [int] $LimitMilliseconds = 100
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'stack-windows.ps1')
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeCreation -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr GetForegroundWindow();
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
public static extern System.IntPtr FindWindowW(string name, string title);
[System.Runtime.InteropServices.DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")]
public static extern System.IntPtr GetWindowLongPtr(System.IntPtr window, int index);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool IsWindow(System.IntPtr window);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool PostMessageW(System.IntPtr window, uint message, System.IntPtr wParam, System.IntPtr lParam);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern System.IntPtr SendMessageW(System.IntPtr window, uint message, System.IntPtr wParam, System.IntPtr lParam);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool GetWindowRect(System.IntPtr window, int[] frame);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetCursorPos(int x, int y);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool ClientToScreen(System.IntPtr window, int[] point);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetWindowPos(System.IntPtr window, System.IntPtr after, int x, int y, int width, int height, uint flags);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetProcessDPIAware();
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfoW(uint action, uint parameter, ref int value, uint flags);
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfoW(uint action, uint parameter, System.IntPtr value, uint flags);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
[PolyvibeCreation.Native]::SetProcessDPIAware() | Out-Null
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("creation-" + [guid]::NewGuid())
$project = Join-Path $data 'My project'
New-Item -ItemType Directory $project | Out-Null
$fixture = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json'
$python = (Get-Command python -ErrorAction Stop).Source
$made = Start-Process $python -NoNewWindow -Wait -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), '500' `
  -RedirectStandardInput $fixture -RedirectStandardOutput (Join-Path $data 'sessions.json')
if ($made.ExitCode -ne 0) { throw 'The sessions were not written' }
$reportPath = Join-Path $Output 'report.json'
Remove-Item $reportPath, "$reportPath.command" -ErrorAction SilentlyContinue
$process = $null
$other = $null
# Windows Server has its animations off: the avatar would keep still. SPI_GETCLIENTAREAANIMATION
# 0x1042, SPI_SETCLIENTAREAANIMATION 0x1043; put back at the end.
$animated = 0
[PolyvibeCreation.Native]::SystemParametersInfoW(0x1042, 0, [ref] $animated, 0) | Out-Null
[PolyvibeCreation.Native]::SystemParametersInfoW(0x1043, 0, [IntPtr] 1, 0) | Out-Null

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "creation-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Stop-Proof([string] $What) {
  Save-Screen 'failed'
  # To the log itself: what `Expect` gives back is often left out. The pointer is not on the screenshot.
  Write-Host "The pointer is at $([System.Windows.Forms.Cursor]::Position)"
  Get-Content $reportPath -Raw -ErrorAction SilentlyContinue | Out-Host
  Get-Content (Join-Path $Output 'app.err.log') -Tail 40 -ErrorAction SilentlyContinue | Out-Host
  throw "FAILED: $What"
}
# Waits for the report to meet `$Condition`, thirty seconds at most; gives the report back.
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 30) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { Stop-Proof "the application ended, exit code $($process.ExitCode) ($What)" }
    try {
      $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if (& $Condition $r) { Write-Host "OK: $What"; return $r }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 100
  }
  Stop-Proof $What
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}
function Send([string] $Keys) { [System.Windows.Forms.SendKeys]::SendWait($Keys) }
function Invoke-PanelClick([string] $Place) {
  $r = Expect "$Place is there to click" { param($r) @($r.$Place).Count -eq 2 }
  [PolyvibeCreation.Native]::SetCursorPos([int]$r.$Place[0], [int]$r.$Place[1]) | Out-Null
  Start-Sleep -Milliseconds 300
  [PolyvibeCreation.Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  [PolyvibeCreation.Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
function New-ProofSession([string] $Name) {
  Send '^+n'
  $null = Expect 'Ctrl+Shift+N opens a draft, the caret in its prompt' {
    param($r) $r.stage -eq 'draft' -and $r.promptFocused -and -not $r.prompt }
  Ask "folder $project"
  Send $Name
  $null = Expect 'the prompt is typed, the folder and the agent chosen' {
    param($r) $r.prompt -eq $Name -and $r.canCreate }
  Save-Screen "draft-$Name"
  Send '{ENTER}'
  $null = Expect "Enter creates $Name and launches its agent" {
    param($r) $r.stage -eq 'none' -and $r.selected -eq $Name -and $r.running -contains $Name -and
      $r.listening -contains $Name }
}

try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  $null = Expect '500 sessions are shown' { param($r) $r.sessions -eq 500 } 240
  Start-Sleep -Seconds 2
  Add-Type -AssemblyName Microsoft.VisualBasic
  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  $null = Expect 'Polyvibe is in front' { param($r) $r.active }
  New-ProofSession 'Background'
  New-ProofSession 'Front'
  $null = Expect 'both sessions are kept' { param($r) $r.sessions -eq 502 }

  # Typed faster than WinUI tells it, in the composer: no letter lost, in the field nor once sent.
  $null = Expect 'the composer is ready' { param($r) $r.composerReady }
  Ask 'focus composer'
  $null = Expect 'the caret is in the composer' { param($r) $r.composerFocused }
  Send 'Fix the failing tests'
  $null = Expect 'the composer holds every letter typed' {
    param($r) $r.composerText -ceq 'Fix the failing tests' -and
      $r.composerDraft -ceq 'Fix the failing tests' }
  Send ' quickly{ENTER}'
  $null = Expect 'Enter sends every letter typed' {
    param($r) $r.composerText -eq '' -and $r.composerDraft -eq '' -and
      $r.echoes -ccontains 'Fix the failing tests quickly' }

  Send '^+p'
  $null = Expect 'Ctrl+Shift+P opens Open Quickly, the caret in its field' {
    param($r) $r.stage -eq 'quickOpen' -and $r.quickFocused }
  $measured = 0
  foreach ($text in @('S', 'Se', 'Session 4', 'Session 42', 'Session 499')) {
    Ask "find $text"
    $measured += 1
    $report = Expect "`"$text`" is found" {
      param($r) @($r.quickMilliseconds).Count -eq $measured -and @($r.quickRows).Count -gt 0 }
  }
  "Search, ms: $($report.quickSearching -join ', '); until drawn: $($report.quickMilliseconds -join ', ')"
  $null = Expect "Open Quickly answers over 500 sessions in under $LimitMilliseconds ms" {
    param($r) ($r.quickMilliseconds | Measure-Object -Maximum).Maximum -lt $LimitMilliseconds } 2
  Send '^a'
  Send 'backgr'
  $null = Expect 'the session created is found' {
    param($r) $r.quickText -eq 'backgr' -and (@($r.quickRows) -join ',') -eq 'Background' }
  Save-Screen 'quick-open'
  Send '{ENTER}'
  $null = Expect 'Enter goes to it' { param($r) $r.stage -eq 'none' -and $r.selected -eq 'Background' }
  Send '^+p'
  $null = Expect 'Open Quickly opens again' { param($r) $r.quickFocused -and -not $r.quickText }
  Send 'Front'
  $null = Expect 'the other session is found' { param($r) @($r.quickRows)[0] -eq 'Front' }
  Send '{ENTER}'
  $null = Expect 'Enter goes to the other' { param($r) $r.stage -eq 'none' -and $r.selected -eq 'Front' }

  # A long text makes the field grow to a limit, then scrolls: never over its buttons (#892).
  foreach ($width in 1000, 760) {
    Ask "size ${width}x640"
    $null = Expect "the window is $width wide" { param($r) $r.windowWidth -eq $width }
    Ask 'compose 0'
    $null = Expect 'an empty message, two lines high' {
      param($r) -not $r.composerText -and $r.composerHeight -ge 55 -and $r.composerHeight -le 65 -and
      $r.composerRoom -ge 40 -and $r.composerCaret }
    Ask 'compose 260'
    $null = Expect 'a longer one makes the field grow' {
      param($r) $r.composerText.Length -eq 260 -and $r.composerHeight -gt 65 -and $r.composerHeight -le 181 -and
      $r.composerRoom -ge 40 -and $r.composerCaret }
    Ask 'compose 5000'
    $null = Expect 'a very long one scrolls in it' {
      param($r) $r.composerText.Length -eq 5000 -and $r.composerHeight -ge 170 -and $r.composerHeight -le 181 -and
      $r.composerRoom -ge 40 -and $r.composerCaret }
    Save-Screen "long-message-$width"
  }
  Ask 'compose 0'
  $null = Expect 'it is low again once empty' {
    param($r) -not $r.composerText -and $r.composerHeight -le 65 -and $r.composerRoom -ge 40 }

  # The title bar's button of the web view (#918), clicked: in turn with the session in a window too
  # narrow for both, as on the Mac, beside it otherwise; it follows the shortcut too.
  function Assert-Web([string] $What, [string] $Title, [string] $Shown) {
    $null = Expect $What { param($r) $r.webButton -ceq $Title -and $r.webShown -ceq $Shown }
  }
  # Moves the window to the top left of the screen (SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE), and
  # waits for the report of that place: the button is at its right end.
  function Move-ToCorner {
    $process.Refresh()
    [PolyvibeCreation.Native]::SetWindowPos($process.MainWindowHandle, [IntPtr]::Zero, 0, 0, 0, 0, 0x15) | Out-Null
    $corner = [int[]] @(0, 0)
    [PolyvibeCreation.Native]::ClientToScreen($process.MainWindowHandle, $corner) | Out-Null
    $right = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Right
    $null = Expect 'the web view''s button is on the screen' {
      param($r) @($r.webButtonPoint).Count -eq 2 -and $r.windowPoint[0] -eq $corner[0] -and
        $r.windowPoint[1] -eq $corner[1] -and $r.webButtonPoint[0] -lt $right - 10 }
  }
  Ask 'size 860x640'
  $null = Expect 'the window is 860 wide' { param($r) $r.windowWidth -eq 860 }
  Move-ToCorner
  Assert-Web 'the web view''s button offers to show it' 'Show Web View' 'hidden'
  Save-Screen 'web-button-hidden'
  Invoke-PanelClick 'webButtonPoint'
  Assert-Web 'a click shows the web view, in turn with the session' 'Hide Web View' 'inTurn(showsWeb: true)'
  Start-Sleep -Seconds 1
  Save-Screen 'web-button-in-turn'
  Invoke-PanelClick 'webButtonPoint'
  Assert-Web 'another shows the session, the web view still open' 'Hide Web View' 'inTurn(showsWeb: false)'
  Send '%+b'
  Assert-Web 'the shortcut shows the web view again' 'Hide Web View' 'inTurn(showsWeb: true)'
  Send '%+(0)'
  $null = Expect 'the sidebar is folded' { param($r) -not $r.sidebarShown }
  Ask 'size 1000x640'
  Assert-Web 'wide enough, they are side by side' 'Hide Web View' 'beside'
  Start-Sleep -Seconds 1
  Move-ToCorner
  Save-Screen 'web-button-beside'
  Invoke-PanelClick 'webButtonPoint'
  Assert-Web 'a click hides the web view' 'Show Web View' 'hidden'
  Send '%+b'
  Assert-Web 'the shortcut shows it, and the button says so' 'Hide Web View' 'beside'
  Send '%+b'
  Assert-Web 'the shortcut hides it, and the button says so' 'Show Web View' 'hidden'

  # Every account's quotas (#920), beside it: the mock agent has no account to tell.
  $null = Expect 'the quotas'' button says what it knows' {
    param($r) $r.quotasButton -ceq 'Quotas, no figure yet' -and @($r.quotasButtonPoint).Count -eq 2 -and
      -not $r.quotasOpen }
  Invoke-PanelClick 'quotasButtonPoint'
  $null = Expect 'a click opens the quotas' {
    param($r) $r.quotasOpen -and @($r.quotasCaptions).Count -eq 1 -and
      @($r.quotasCaptions)[0] -ceq 'No account can tell its quota.' }
  Start-Sleep -Seconds 1
  Save-Screen 'quotas'
  Send '{ESC}'
  $null = Expect 'Escape closes them' { param($r) -not $r.quotasOpen }

  # The session's aside (#921), beside them: asked with the keyboard, answered by the mock agent.
  $null = Expect 'the aside''s button is offered, empty' {
    param($r) (@($r.asideButton) -join ',') -ceq 'enabled,outline,bare,Aside' -and
      @($r.asideButtonPoint).Count -eq 2 -and -not $r.aside.open }
  Invoke-PanelClick 'asideButtonPoint'
  $null = Expect 'a click opens the aside, the caret in its field' {
    param($r) $r.aside.open -and -not $r.aside.detached -and $r.aside.hasKeyboard -and @($r.aside.messages).Count -eq 0 }
  Start-Sleep -Seconds 1
  Save-Screen 'aside-empty'
  Send 'Is it safe'
  $null = Expect 'the question is written there, and not to the session' {
    param($r) $r.aside.field -ceq 'Is it safe' -and -not $r.composerDraft }
  Send '{ENTER}'
  $null = Expect 'Enter asks it, and it is answered' {
    param($r) @($r.aside.messages).Count -eq 2 -and @($r.aside.messages)[0].Contains('Is it safe') -and
      @($r.aside.messages)[1].Contains('Mock aside on') -and -not $r.aside.answering -and
      -not $r.aside.failure -and -not $r.aside.field -and @($r.asideButton)[1] -ceq 'filled' }
  Start-Sleep -Seconds 1
  Save-Screen 'aside'
  Send '{ESC}'
  $null = Expect 'Escape closes it, and its button stays filled' {
    param($r) -not $r.aside.open -and (@($r.asideButton)[0..2] -join ',') -ceq 'enabled,filled,bare' }
  Start-Sleep -Milliseconds 500
  Invoke-PanelClick 'asideButtonPoint'
  $null = Expect 'it is as it was left' {
    param($r) $r.aside.open -and $r.aside.blocksDrawn -eq 2 -and $r.aside.hasKeyboard }
  Ask 'aside detach'
  $null = Expect 'it goes to a window of its own' {
    param($r) $r.aside.open -and $r.aside.detached -and $r.aside.blocksDrawn -eq 2 }
  Start-Sleep -Seconds 1
  Save-Screen 'aside-window'
  Ask 'aside erase'
  $null = Expect 'erased, it is empty and its button too' {
    param($r) $r.aside.open -and @($r.aside.messages).Count -eq 0 -and @($r.asideButton)[1] -ceq 'outline' }
  Ask 'aside attach'
  $null = Expect 'it goes back under its button' {
    param($r) $r.aside.open -and -not $r.aside.detached -and $r.aside.hasKeyboard }
  Send '{ESC}'
  $null = Expect 'Escape closes it again' { param($r) -not $r.aside.open }
  # From a message, whose control is under it.
  Ask 'sample 6'
  Start-Sleep -Seconds 1
  Save-Screen 'aside-control'
  Ask 'aside quote'
  $null = Expect 'a message is asked about in the aside' {
    param($r) $r.aside.open -and $r.aside.quote -and $r.aside.hasKeyboard }
  Start-Sleep -Seconds 1
  Save-Screen 'aside-quote'
  Send '{ESC}'
  $null = Expect 'Escape closes it once more' { param($r) -not $r.aside.open }
  Ask 'select Background'
  $null = Expect 'another session is shown' { param($r) $r.selected -eq 'Background' }
  Ask 'select Front'
  $null = Expect 'the session has its own conversation again' { param($r) $r.selected -eq 'Front' }

  Send '%+(0)'
  $null = Expect 'the sidebar is back' { param($r) $r.sidebarShown }
  Ask 'size 760x640'
  # As before the web view: the session's own content then widens it, to 797 points in English, and the
  # report may miss the 760 in between.
  $null = Expect 'the window is narrow again' { param($r) $r.windowWidth -ge 760 -and $r.windowWidth -lt 860 }

  Ask 'ask Background'
  $null = Expect 'a request of the session in the background is in the palette' {
    param($r) (@($r.cards) -join ',') -eq 'Background' }
  Save-Screen 'palette'
  Send '%+p'
  Start-Sleep -Seconds 1
  # "Show All" has the keyboard first, then "Allow".
  Send '{TAB}'
  Send ' '
  $null = Expect 'Alt+Shift+P, Tab then Space answers it' {
    param($r) @($r.cards).Count -eq 0 -and $r.outcome }
  $null = Expect 'the session on screen is the same, the panel hidden' {
    param($r) $r.selected -eq 'Front' -and -not $r.panel }

  # Folded again while a request waits, the title bar says so (#922): its button shows the palette, the
  # keyboard on its card.
  $null = Expect 'no button of the requests while none waits' { param($r) $r.requestsButton -ceq '' }
  Ask 'ask Background'
  $null = Expect 'another request comes' {
    param($r) (@($r.cards) -join ',') -eq 'Background' -and $r.requestsButton -ceq '' }
  Send '%+(0)'
  $null = Expect 'the sidebar folded, a button says that a request waits' {
    param($r) -not $r.sidebarShown -and $r.requestsButton -ceq 'Pending requests: 1' -and
      @($r.requestsButtonPoint).Count -eq 2 }
  Start-Sleep -Seconds 1
  Save-Screen 'requests-button'
  Invoke-PanelClick 'requestsButtonPoint'
  $null = Expect 'a click shows the palette, and the button goes' {
    param($r) $r.sidebarShown -and $r.requestsButton -ceq '' }
  Start-Sleep -Seconds 1
  Send '{TAB}'
  Send ' '
  $null = Expect 'the card has the keyboard: Tab then Space answers it' {
    param($r) @($r.cards).Count -eq 0 -and $r.selected -eq 'Front' }

  # The request of the session on screen: in its conversation, answered there (#886).
  Ask 'ask Front'
  $null = Expect 'the conversation shows its session''s request, and the sidebar that it waits' {
    param($r) $r.conversationCard.answers -ge 2 -and (@($r.waiting) -join ',') -eq 'Front' -and
      @($r.cards).Count -eq 0 }
  Start-Sleep -Seconds 1
  Save-Screen 'conversation-request'
  # Talked over in the aside (#921), it still waits for its answer.
  Ask 'aside request'
  $null = Expect 'what the agent asks opens the aside' {
    param($r) $r.aside.open -and $r.aside.hasKeyboard -and (@($r.waiting) -join ',') -eq 'Front' }
  Send '{ESC}'
  $null = Expect 'the aside is closed, the request still there' {
    param($r) -not $r.aside.open -and $r.conversationCard.answers -ge 2 }
  Send '%+p'
  Start-Sleep -Seconds 1
  Send '{TAB}'
  Send ' '
  $null = Expect 'Alt+Shift+P, Tab then Space answers it in the conversation' {
    param($r) -not $r.conversationCard.title -and $r.outcome -like 'Allowed*' -and @($r.waiting).Count -eq 0 }
  # A menu no hook reports: said all the same, its terminal a button away.
  Ask 'menu Front'
  $null = Expect 'a menu nobody knows is said to wait' {
    param($r) $r.conversationCard.terminalOnly -and (@($r.waiting) -join ',') -eq 'Front' }
  Start-Sleep -Seconds 1
  Save-Screen 'conversation-menu'
  Send '%+p'
  Start-Sleep -Seconds 1
  Send ' '
  $null = Expect 'its button shows the agent''s terminal' { param($r) $r.showsTerminal }
  Start-Sleep -Seconds 1
  Save-Screen 'conversation-terminal'
  # Enough lines for the menu to leave the foot of the screen.
  foreach ($line in 1..4) { Send 'Vanilla{ENTER}' }
  $null = Expect 'answered in the terminal, it waits no more' {
    param($r) -not $r.conversationCard.title -and @($r.waiting).Count -eq 0 }
  Ask 'present conversation'
  $null = Expect 'the conversation is back' { param($r) -not $r.showsTerminal }

  # The menu of the agent, under the conversation, while its agent runs (#901): its models are there,
  # and the one chosen reaches the agent.
  $null = Expect 'the menu of the agent lists its models' {
    param($r) $r.running -contains 'Front' -and $r.agentMenu -contains 'Mock Deep' -and
      $r.agentModel -eq 'mock-fast' -and @($r.agentMenuPoint).Count -eq 2 }
  # The bar is at the foot of the window, which Windows placed lower than the runner's screen holds:
  # to its top, at the same size (SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE).
  $process.Refresh()
  [PolyvibeCreation.Native]::SetWindowPos($process.MainWindowHandle, [IntPtr]::Zero, 100, 0, 0, 0, 0x15) | Out-Null
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
  $corner = [int[]] @(0, 0)
  [PolyvibeCreation.Native]::ClientToScreen($process.MainWindowHandle, $corner) | Out-Null
  # Of the window where it is now: the report written before the move may have it on the screen too, and
  # the click would go where it was.
  $null = Expect 'its button is on the screen' {
    param($r) @($r.agentMenuPoint).Count -eq 2 -and $r.windowPoint[0] -eq $corner[0] -and
      $r.windowPoint[1] -eq $corner[1] -and $r.agentMenuPoint[1] -lt $screen.Bottom - 10 }
  Invoke-PanelClick 'agentMenuPoint'
  $null = Expect 'a click opens it' { param($r) $r.agentMenuOpen }
  Start-Sleep -Seconds 1
  Save-Screen 'agent-menu'
  # "Switch To", its only entry to press, then "Mock Fast" and "Mock Deep".
  Send '{DOWN}'
  Send '{RIGHT}'
  Start-Sleep -Seconds 1
  Save-Screen 'agent-models'
  Send '{DOWN}'
  Send '{ENTER}'
  $null = Expect 'the switch opens on the model chosen' {
    param($r) $r.stage -eq 'switching' -and $r.switch.model -eq 'mock-deep' -and $r.switch.ready }
  Start-Sleep -Seconds 1
  Save-Screen 'agent-switch'
  Send '^{ENTER}'
  $null = Expect 'Ctrl+Enter starts the agent again with that model' {
    param($r) $r.stage -eq 'none' -and $r.selected -eq 'Front' -and $r.running -contains 'Front' -and
      $r.agentModel -eq 'mock-deep' }
  # The mark is left out: PowerShell 5 reads this file in the system's code page.
  $null = Expect 'the menu says so' {
    param($r) @($r.agentMenu -like '? Mock Deep').Count -eq 1 -and -not $r.agentMenuOpen }

  # Every click opens it, and it stays while its agent writes and the window is drawn again; now and
  # then after the terminal or another session was shown.
  foreach ($turn in 1..40) {
    if ($turn % 10 -eq 5) {
      Ask 'present terminal'
      $null = Expect 'the terminal is shown' { param($r) $r.showsTerminal }
      Ask 'present conversation'
      $null = Expect 'the conversation is back' { param($r) -not $r.showsTerminal }
    } elseif ($turn % 10 -eq 0) {
      Ask 'select Background'
      $null = Expect 'the other session is shown' { param($r) $r.selected -eq 'Background' }
      Ask 'select Front'
      $null = Expect 'the session is back' { param($r) $r.selected -eq 'Front' }
    }
    Invoke-PanelClick 'agentMenuPoint'
    $null = Expect "click $turn opens it" { param($r) $r.agentMenuOpen }
    Ask "write turn $turn"
    $report = Expect "the agent writes meanwhile ($turn)" {
      param($r) $r.echoes -ccontains "turn $turn" }
    if (-not $report.agentMenuOpen) { Stop-Proof "the menu closed by itself ($turn)" }
    Send '{ESC}'
    $null = Expect "Escape closes it ($turn)" { param($r) -not $r.agentMenuOpen }
    # A click on the button of an open menu closes it: one that soon after is taken for it.
    Start-Sleep -Milliseconds 400
  }

  # Left open, it goes with its session.
  Start-Sleep -Seconds 1
  Invoke-PanelClick 'agentMenuPoint'
  $null = Expect 'a click opens it again' { param($r) $r.agentMenuOpen }
  Ask 'select Background'
  $null = Expect 'another session closes it' {
    param($r) $r.selected -eq 'Background' -and -not $r.agentMenuOpen }
  Ask 'select Front'
  $null = Expect 'the session is back' { param($r) $r.selected -eq 'Front' }

  # Off by default, as on the Mac.
  Ask 'panel on'
  # Another application in front: the panel shows over it and leaves it the keyboard.
  $other = Start-Process notepad.exe -PassThru
  Start-Sleep -Seconds 3
  [Microsoft.VisualBasic.Interaction]::AppActivate($other.Id) | Out-Null
  $null = Expect 'Polyvibe is no longer in front' { param($r) -not $r.active }
  $front = [PolyvibeCreation.Native]::GetForegroundWindow()
  Ask 'ask Background'
  $report = Expect 'the panel shows the request' {
    param($r) $r.panel -and @($r.panelAnswer).Count -eq 2 }
  Start-Sleep -Seconds 1
  Save-Screen 'panel'
  if ([PolyvibeCreation.Native]::GetForegroundWindow() -ne $front) { Stop-Proof 'the panel took the keyboard' }
  'OK: the other application keeps the keyboard'
  $panel = [PolyvibeCreation.Native]::FindWindowW([NullString]::Value, 'Pending Requests')
  if ($panel -eq [IntPtr]::Zero) { Stop-Proof 'the panel''s window is not found' }
  # GWL_EXSTYLE; WS_EX_TOPMOST 0x8, WS_EX_NOACTIVATE 0x08000000.
  $style = [PolyvibeCreation.Native]::GetWindowLongPtr($panel, -20).ToInt64()
  if (($style -band 0x08000008) -ne 0x08000008) { Stop-Proof ('the panel is not topmost: 0x{0:X}' -f $style) }
  'OK: the panel is above the others'
  # The avatar (#510): it speaks and blinks, and a click on it folds the requests.
  $null = Expect 'the avatar moves in the panel, its mouth with it' {
    param($r) @($r.avatarExpressions).Count -ge 3 -and @($r.avatarExpressions -like 'mouth*').Count -gt 0 }
  Invoke-PanelClick 'panelAvatar'
  $null = Expect 'a click on the avatar folds the requests' {
    param($r) $r.panel -and $r.panelFolded -and @($r.panelAnswer).Count -eq 0 -and @($r.panelAvatar).Count -eq 2 }
  Start-Sleep -Seconds 1
  Save-Screen 'panel-folded'
  Invoke-PanelClick 'panelAvatar'
  $null = Expect 'another shows them again' {
    param($r) -not $r.panelFolded -and @($r.panelAnswer).Count -eq 2 }
  Start-Sleep -Seconds 1
  Invoke-PanelClick 'panelAnswer'
  $null = Expect 'a click in the panel answers' { param($r) @($r.cards).Count -eq 0 -and $r.outcome }
  if ([PolyvibeCreation.Native]::GetForegroundWindow() -ne $front) { Stop-Proof 'the click took the keyboard' }
  'OK: the click leaves the keyboard to the other application'
  # 30 % here, not 25: the stack goes at once from 1,452 to 2,136 KB (26 %) when another application
  # comes in front just after the panel is turned on, and no further. The same 2,136 KB with 5,000 or
  # 20,000 characters, 50 or 500 sessions, the panel turned on once or five times. It depends on the
  # moment: not seen with two seconds between the two. Its cause is not known (#897).
  Assert-Stack $process 'drafts, sessions launched and requests, over 500 sessions' -Percent 30

  # Closed, the panel is hidden and comes back with the next request, whichever way it is asked to:
  # WM_CLOSE 0x10, as another program does, WM_SYSCOMMAND 0x112 with SC_CLOSE 0xF060, as its menu does,
  # and a click on its close button (#950).
  foreach ($way in 'a message', 'its menu', 'its button') {
    Ask 'ask Background'
    $null = Expect 'the panel shows a request' { param($r) $r.panel -and @($r.panelAnswer).Count -eq 2 }
    switch ($way) {
      'a message' { [PolyvibeCreation.Native]::PostMessageW($panel, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) | Out-Null }
      'its menu' { [PolyvibeCreation.Native]::PostMessageW($panel, 0x112, [IntPtr] 0xF060, [IntPtr]::Zero) | Out-Null }
      'its button' {
        # Once the panel has its size, which follows the request.
        Start-Sleep -Seconds 1
        $frame = [int[]] @(0, 0, 0, 0)
        [PolyvibeCreation.Native]::GetWindowRect($panel, $frame) | Out-Null
        $x = $frame[2] - 28
        $y = $frame[1] + 14
        # WM_NCHITTEST 0x84, HTCLOSE 20.
        $part = [PolyvibeCreation.Native]::SendMessageW($panel, 0x84, [IntPtr]::Zero, [IntPtr] ($y * 65536 + $x)).ToInt64()
        if ($part -ne 20) { Stop-Proof "the panel's close button is not at $x, $y (part $part)" }
        [PolyvibeCreation.Native]::SetCursorPos($x, $y) | Out-Null
        Start-Sleep -Milliseconds 300
        [PolyvibeCreation.Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
        [PolyvibeCreation.Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
      }
    }
    # Its request still waits and Polyvibe is still behind: nothing else hid it.
    $null = Expect "closed by $way, it leaves the screen" {
      param($r) -not $r.panel -and -not $r.active -and (@($r.cards) -join ',') -eq 'Background' }
    if (-not [PolyvibeCreation.Native]::IsWindow($panel)) { Stop-Proof "closed by $way, its window is gone" }
    [PolyvibeCreation.Native]::SetCursorPos(10, 10) | Out-Null
    Ask 'allow first'
    $null = Expect 'the request is answered, the panel closed' { param($r) @($r.cards).Count -eq 0 }
  }
  Ask 'ask Background'
  $null = Expect 'the panel comes back with the next request' {
    param($r) $r.panel -and @($r.panelAnswer).Count -eq 2 }
  Start-Sleep -Seconds 1
  Save-Screen 'panel-back'
  # The pointer is elsewhere: its close button is not the red of one pointed at.
  $bitmap = New-Object System.Drawing.Bitmap (Join-Path $Output 'creation-panel-back.png')
  [PolyvibeCreation.Native]::GetWindowRect($panel, $frame) | Out-Null
  $colour = $bitmap.GetPixel($frame[2] - 40, $frame[1] + 6)
  $bitmap.Dispose()
  if ($colour.R -gt 180 -and $colour.G -lt 90) { Stop-Proof "the panel's close button stayed red ($colour)" }
  'OK: its close button is at rest'
} finally {
  [PolyvibeCreation.Native]::SystemParametersInfoW(0x1043, 0, [IntPtr] $animated, 0) | Out-Null
  foreach ($started in @($other, $process)) {
    if ($started -and -not $started.HasExited) { Stop-Process -Id $started.Id -Force }
  }
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
