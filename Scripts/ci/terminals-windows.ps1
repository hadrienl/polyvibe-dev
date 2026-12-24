# The side terminals of the real window (#504), on the sessions a Mac wrote: a first launch opens
# the session again on a stand-in for its agent, shows the agent's terminal, then a panel of it in
# the conversation; it opens the drawer, types in a shell, opens a second tab, names it, is asked
# before closing it while a command runs, resizes, hides and shows it, drags a tab and clicks one
# twice with the real pointer, drops a file, makes the window narrow and low (`TerminalsProof`). A second
# launch on the same data finds the drawer as it was: its tabs, its height, what its shells showed.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -Namespace PolyvibeTerminals -Name Native -MemberDefinition @'
[DllImport("user32.dll")]
public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")]
public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("terminals-" + [guid]::NewGuid())
New-Item -ItemType Directory $data | Out-Null
$repository = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$project = Join-Path $data 'project'
New-Item -ItemType Directory -Force (Join-Path $project '.claude\worktrees\feat-488') | Out-Null
# In a folder that is here, with the agent this version knows.
$sessions = [IO.File]::ReadAllText((Join-Path $repository 'Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json'))
$sessions = $sessions.Replace('/Users/someone/Projects/polyvibe', $project.Replace('\', '\\'))
$sessions = $sessions -replace '("providerID"\s*:\s*)"claude"', '$1"claude-code"'
[IO.File]::WriteAllText((Join-Path $data 'sessions.json'), $sessions)
$agent = Join-Path $data 'agent'
New-Item -ItemType Directory $agent | Out-Null
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$agent\claude.exe" (Join-Path $repository 'Scripts\ci\terminals-agent\claude.cs')
if ($LASTEXITCODE -ne 0) { throw "The stand-in for the agent was not built: $LASTEXITCODE" }
$path = $env:PATH
$script:process = $null
function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "terminals-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Test-Step($Report, [string] $Step) {
  if ($Report.step -ne $Step -or -not $Report.done) { return $false }
  # On one line, and wholly in the window (#857).
  if ($Report.barHeight -le 0 -or $Report.barHeight -ge 55 -or [math]::Abs($Report.barUnder) -ge 1) { return $false }
  if ($Report.barNeeds -le 0 -or $Report.barNeeds -gt $Report.barOffered) { return $false }
  if ($Step -eq 'fits') { return $true }
  if ($Report.agentTerminal -ne ($Step -eq 'terminal')) { return $false }
  if (($Report.block -eq '/model') -ne ($Step -eq 'block')) { return $false }
  if ($Step -in @('agent', 'terminal', 'block', 'blockClosed')) {
    return ($Report.agentText -like '*PROOF-AGENT*' -and $Report.agentGrid[0] -gt 40)
  }
  if ($Report.drawer -ne ($Step -ne 'hidden')) { return $false }
  $second = $Step -notin @('opened', 'typed')
  $tabs = @($Report.tabs)
  if ($tabs.Count -ne $(if ($Step -eq 'third') { 3 } elseif ($second) { 2 } else { 1 })) { return $false }
  if ($second -and $Step -ne 'second' -and $tabs[$(if ($Step -eq 'moved') { 0 } else { 1 })] -ne
    $(if ($Step -in @('named', 'front', 'dropped', 'narrow', 'wide', 'restored')) { 'Tests' } else { 'Build' })) { return $false }
  if ($Report.renaming -ne ($Step -eq 'renaming')) { return $false }
  # Tabs as wide as their titles: without them, a tab and its cross are 61 points.
  if ($Step -in @('switched', 'web', 'named', 'narrow', 'wide') -and
    $Report.tabPoints[1][0] - $Report.tabPoints[0][0] -lt 85) { return $false }
  if (($Report.asks -ne '') -ne ($Step -eq 'asked')) { return $false }
  if ($Step -in @('typed', 'switched', 'shown', 'web', 'session', 'back', 'front', 'wide') -and
    $Report.text -notlike '*POLYVIBE-42*') { return $false }
  # A console erases the screen as it starts: what the shell before showed is in the scrollback.
  if ($Step -eq 'restored' -and $Report.buffer -notlike '*POLYVIBE-42*') { return $false }
  if ($Step -in @('resized', 'switched', 'shown', 'web', 'session', 'back', 'moved', 'movedBack', 'renaming',
      'front', 'dropped', 'wide', 'restored') -and [math]::Abs($Report.height - 300) -ge 1) { return $false }
  if ($Step -ne 'hidden' -and ($Report.grid[0] -le 40 -or $Report.grid[1] -lt 3)) { return $false }
  return $true
}
# The real pointer and keys of the steps that wait for them (#820).
function Use-Tabs([string] $Step) {
  if ($Step -notin @('moved', 'movedBack', 'renaming', 'named')) { return }
  [Microsoft.VisualBasic.Interaction]::AppActivate($script:process.Id) | Out-Null
  Start-Sleep -Milliseconds 300
  if ($Step -eq 'named') { [System.Windows.Forms.SendKeys]::SendWait('^aTests{ENTER}'); return }
  $points = (Get-Content $env:POLYVIBE_TERMINALS_REPORT -Raw -Encoding UTF8 | ConvertFrom-Json).tabPoints
  $from = $points[0]
  $to = $points[1]
  if ($Step -eq 'renaming') {
    [PolyvibeTerminals.Native]::SetCursorPos([int]$to[0], [int]$to[1]) | Out-Null
    Start-Sleep -Milliseconds 100
    foreach ($click in 1..2) {
      [PolyvibeTerminals.Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
      [PolyvibeTerminals.Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
      Start-Sleep -Milliseconds 120
    }
    return
  }
  [PolyvibeTerminals.Native]::SetCursorPos([int]$from[0], [int]$from[1]) | Out-Null
  Start-Sleep -Milliseconds 100
  [PolyvibeTerminals.Native]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
  foreach ($part in 1..4) {
    Start-Sleep -Milliseconds 100
    [PolyvibeTerminals.Native]::SetCursorPos([int]($from[0] + ($to[0] + 20 - $from[0]) * $part / 4), [int]$to[1]) | Out-Null
  }
  Start-Sleep -Milliseconds 300
  Save-Screen "$Step-dragging"
  [PolyvibeTerminals.Native]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
}
function Invoke-Phase([string] $Phase, [string[]] $Steps) {
  Remove-Item $env:POLYVIBE_TERMINALS_REPORT -ErrorAction SilentlyContinue
  $env:POLYVIBE_TERMINALS_PHASE = $Phase
  $log = Join-Path $Output "app-$Phase.err.log"
  $script:process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output "app-$Phase.log") -RedirectStandardError $log
  # Read before it ends: without the handle its exit code is lost.
  $null = $script:process.Handle
  $first = $true
  foreach ($step in $Steps) {
    $deadline = (Get-Date).AddSeconds($(if ($first) { 240 } else { 90 }))
    $first = $false
    $matched = $false
    $report = $null
    if ($step -eq 'closed') {
      # Real keys, in the terminal that has the keyboard: they are the window's, not its shell's.
      [Microsoft.VisualBasic.Interaction]::AppActivate($script:process.Id) | Out-Null
      Start-Sleep -Milliseconds 500
      [System.Windows.Forms.SendKeys]::SendWait('^+w')
    }
    Use-Tabs $step
    while ((Get-Date) -lt $deadline) {
      if ($script:process.HasExited) {
        Get-Content $log -Tail 40
        throw "The application ended at $step, exit code $($script:process.ExitCode)"
      }
      try {
        $report = Get-Content $env:POLYVIBE_TERMINALS_REPORT -Raw -Encoding UTF8 | ConvertFrom-Json
        $matched = Test-Step $report $step
      } catch { $matched = $false }
      if ($matched) { break }
      Start-Sleep -Milliseconds 100
    }
    Save-Screen $step
    if (-not $matched) { throw "The terminals did not reach the step ${step}: $($report | ConvertTo-Json -Compress)" }
    "OK: $step"
    if ($step -in @('fits', 'web', 'dropped', 'narrow', 'wide', 'restored')) {
      # What the drawer was fitted to, for a height under the one asked (#820).
      "  window $($report.windowHeight), session and drawer $($report.room), kept for the session $($report.reserved) + its least height, bar under it $($report.barHeight) and $($report.barUnder) above the bottom, at step $($report.barStep) needing $($report.barNeeds) of $($report.barOffered), drawer $($report.height)"
    }
  }
  if (-not $script:process.WaitForExit(30000)) { throw 'Still running after its quit' }
}
try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:PATH = $agent + ';' + $path
  $env:POLYVIBE_TERMINALS_REPORT = Join-Path $Output 'report.json'
  Invoke-Phase 'first' @('fits', 'agent', 'terminal', 'block', 'blockClosed', 'opened', 'typed', 'second', 'renamed', 'running', 'asked', 'kept', 'resized', 'switched', 'hidden', 'shown', 'web', 'session', 'third',
    'closed', 'back', 'moved', 'movedBack', 'renaming', 'named', 'front', 'dropped', 'narrow', 'wide')
  Invoke-Phase 'restored' @('fits', 'restored')
  'OK: the drawer came back after a restart'
} finally {
  $env:PATH = $path
  if ($script:process -and -not $script:process.HasExited) { Stop-Process -Id $script:process.Id -Force }
  Remove-Item Env:POLYVIBE_TERMINALS_REPORT, Env:POLYVIBE_TERMINALS_PHASE, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
