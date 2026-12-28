# Lab #905: drives the published beta while fake Codex sessions reach their limit.
param([string] $Executable, [string] $Output, [string] $Scenario, [int] $Seconds = 100)
$ErrorActionPreference = 'Stop'
$heap = if ($Scenario -like '*-full') { 3 } elseif ($Scenario -like '*-light') { 2 } elseif ($Scenario -like '*-heap') { 1 } else { -1 }
$Scenario = $Scenario -replace '-(full|light|heap)$', ''
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic, UIAutomationClient, UIAutomationTypes
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$root = Join-Path $env:RUNNER_TEMP 'lab905'
$bin = Join-Path $root 'bin'; $data = Join-Path $root 'data'; $home905 = Join-Path $root 'codex'; $work = Join-Path $root 'work'
New-Item -ItemType Directory -Force $bin, $home905, $work | Out-Null
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\codex.exe" (Join-Path $PSScriptRoot 'codex.cs')
Copy-Item (Join-Path $PSScriptRoot 'fake_codex.py') $bin
if ($Scenario -like '*quota*') { $env:LAB_QUOTA = '1'; $env:LAB_RESET = if ($Scenario -like '*relaunch*') { '1200' } else { '150' }; $Seconds = 400 }
if ($Scenario -like 'ask*') { $env:LAB_ASKS = '1' }
if ($Scenario -match '^(replay|children)') { $env:LAB_MODE = $Matches[1]; if ($Scenario -like '*-web*') { $env:LAB_WEB = '1' }; $mta = $Scenario -like '*-mta*'; if ($mta) { $env:POLYVIBE_APARTMENT = 'mta' }; $env:POLYVIBE_SHELL_REPORT = Join-Path $env:RUNNER_TEMP 'shell.json'; $env:LAB_ASKS = '1'; $env:LAB_QUOTA = '1'; $env:LAB_RESET = '3000' }
python (Join-Path $PSScriptRoot 'prepare.py') $data $home905 $bin $work
if ($LASTEXITCODE) { throw 'prepare failed' }
$key = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\Polyvibe.exe'
$dumps = Join-Path $root 'dumps'; New-Item -ItemType Directory -Force $dumps | Out-Null
New-Item -Force $key | Out-Null
Set-ItemProperty $key DumpFolder $dumps; Set-ItemProperty $key DumpType 1; Set-ItemProperty $key DumpCount 100 -Type DWord
if ($heap -ge 0) {
  # The heap that stops the application at the use of what was freed, for this one program.
  $options = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Polyvibe.exe'
  New-Item -Force $options | Out-Null
  Set-ItemProperty $options GlobalFlag 0x02000000 -Type DWord
  Set-ItemProperty $options PageHeapFlags $heap -Type DWord
}
$env:PATH = "$bin;$env:PATH"; $env:CODEX_HOME = $home905; $env:VIBE_DATA_DIRECTORY = $data
$env:LAB_PYTHON = (Get-Command python).Source
if ($Scenario -notlike '*host' -and -not $env:LAB_MODE) { $env:VIBE_TERMINAL_HOST = 'off' }
function Save-Screen([string] $Name) {
  $b = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $b.Width, $b.Height
  $g = [System.Drawing.Graphics]::FromImage($bitmap)
  try { $g.CopyFromScreen($b.Location, [System.Drawing.Point]::Empty, $b.Size); $bitmap.Save((Join-Path $Output "$Name.png")) } finally { $g.Dispose(); $bitmap.Dispose() }
}
function Send([string] $Keys, [int] $Wait = 250) {
  if ($process.HasExited) { return }
  try { [System.Windows.Forms.SendKeys]::SendWait($Keys) } catch { Write-Host "keys: $_" }
  Start-Sleep -Milliseconds $Wait
}
function Front { try { [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null } catch { } }
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class Lab { [DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfoW(uint a, uint p, ref int v, uint f);
  [DllImport("user32.dll", SetLastError = true)] public static extern bool SystemParametersInfoW(uint a, uint p, IntPtr v, uint f);
  [DllImport("user32.dll")] public static extern int GetGuiResources(IntPtr p, int f);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern void mouse_event(uint f, uint x, uint y, uint d, IntPtr e);
  public static void Click(double x, double y) { SetCursorPos((int)x, (int)y); System.Threading.Thread.Sleep(60); mouse_event(2, 0, 0, 0, IntPtr.Zero); System.Threading.Thread.Sleep(40); mouse_event(4, 0, 0, 0, IntPtr.Zero); } }
'@
$A = [System.Windows.Automation.AutomationElement]
# Windows Server has its animations off, a tester's PC has them on: the list then animates its rows.
$animated = 0; [void][Lab]::SystemParametersInfoW(0x1042, 0, [ref] $animated, 0)
[void][Lab]::SystemParametersInfoW(0x1043, 0, [IntPtr] 1, 2)
$now = 0; [void][Lab]::SystemParametersInfoW(0x1042, 0, [ref] $now, 0)
Write-Host "animations: $animated, then $now"
try { Set-DisplayResolution -Width 1920 -Height 1080 -Force -ErrorAction Stop; Start-Sleep -Seconds 2 } catch { Write-Host "screen: $($_.Exception.Message)" }
$b = [System.Windows.Forms.SystemInformation]::VirtualScreen; Write-Host "screen: $($b.Width) x $($b.Height)"
if ($env:LAB_WEB) { Start-Process (Get-Command python).Source -WindowStyle Hidden -ArgumentList ('"' + (Join-Path $PSScriptRoot '..\web-pages.py') + '" 8506 8507') }
function Has-Web { $process.Refresh(); [bool]@($process.Modules | Where-Object { $_.ModuleName -eq 'EmbeddedBrowserWebView.dll' }).Count }
$webs = 0
$slow = if ($heap -ge 0) { 4 } else { 1 }
# The first card of the sidebar's panel, not the one of the conversation.
function Card-Spot {
  try {
    $window = $A::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
    foreach ($b in $window.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, 'Skip')))) {
      $r = $b.Current.BoundingRectangle
      if (-not $r.IsEmpty -and $r.X -lt 270 -and -not $b.Current.IsOffscreen) { return @(($r.X + $r.Width / 2), ($r.Y + $r.Height / 2)) }
    }
  } catch { Write-Host "spot: $($_.Exception.Message)" }
}
function Find([string] $Name, $Type) {
  foreach ($window in $A::RootElement.FindAll('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))) {
    $found = $window.FindFirst('Descendants', (New-Object System.Windows.Automation.AndCondition(
      (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $Name)),
      (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, $Type)))))
    if ($found) { return $found }
  }
}
$script:answers = 0
function Click-One([string] $Name, $Type) {
  try {
    $element = Find $Name $Type
    if (-not $element -or $element.Current.IsOffscreen) { return $false }
    $r = $element.Current.BoundingRectangle
    if ($r.IsEmpty) { return $false }
    [Lab]::Click($r.X + $r.Width / 2, $r.Y + $r.Height / 2); return $true
  } catch { Write-Host "click ${Name}: $($_.Exception.Message)"; return $false }
}
function Usage-Button {
  $window = $A::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
  if (-not $window) { return }
  foreach ($b in $window.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)))) {
    if ($script:named -lt 25) { $script:named += 1; Write-Host "button: $($b.Current.Name)" }
    if ($b.Current.Name -match '%|[Uu]sage|token|[Cc]ontext' -and -not $b.Current.IsOffscreen) { return $b }
  }
}
function Point-At($Element) {
  $r = $Element.Current.BoundingRectangle
  if (-not $r.IsEmpty) { [void][Lab]::SetCursorPos([int]($r.X + $r.Width / 2), [int]($r.Y + $r.Height / 2)) }
}
function Click-Row([int] $Index) {
  try {
    $window = $A::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
    $rows = $window.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
    if ($rows.Count -eq 0) { return }
    $r = $rows[$Index % $rows.Count].Current.BoundingRectangle
    if (-not $r.IsEmpty) { [Lab]::Click($r.X + $r.Width / 2, $r.Y + $r.Height / 2) }
  } catch { Write-Host "row: $($_.Exception.Message)" }
}
function Say([string] $What) {
  $process.Refresh()
  if (-not $process.HasExited) { Write-Host ("{0,4:N0} s {1}: {2} MB, {3} handles, {4} threads, {5} gdi, {6} user" -f ((Get-Date) - $since).TotalSeconds, $What, [int]($process.WorkingSet64/1MB), $process.HandleCount, $process.Threads.Count, [Lab]::GetGuiResources($process.Handle, 0), [Lab]::GetGuiResources($process.Handle, 1)) }
}
function Maximize-All {
  foreach ($window in $A::RootElement.FindAll('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))) {
    try { $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).SetWindowVisualState('Maximized') } catch { Write-Host "maximize: $($_.Exception.Message)" }
  }
}
function Show-Crash {
  Start-Sleep -Seconds 6
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } -ErrorAction SilentlyContinue | Where-Object { $_.Id -in 1000, 1001, 1026 } | ForEach-Object { Write-Host "--- $($_.Id)`n$($_.Message)" }
  $dump = Get-ChildItem $dumps -Filter *.dmp | Select-Object -First 1
  $cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
  if ($dump -and (Test-Path $cdb)) {
    $text = "$Output\cdb.txt"
    $d = Start-Process $cdb -PassThru -WindowStyle Hidden -RedirectStandardOutput $text -ArgumentList '-z', "`"$($dump.FullName)`"", '-y', "`"srv*$root\symbols*https://msdl.microsoft.com/download/symbols`"", '-c', '"~.; .ecxr; r; kc 60; !heap -p -a @rcx; !heap -p -a @rsi; !pde.dse; ~0s; kc 60; q"'
    if (-not $d.WaitForExit(150000)) { $d.Kill() }
    Get-Content $text | Select-Object -Last 170
  }
}
# The tester's two stops, played again and again, each time from the same data.
function Start-Client([int] $Cycle) {
  $process.Refresh()
  $script:client = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$(Join-Path $PSScriptRoot 'client.ps1')`"", $process.Id, ([int64]$process.MainWindowHandle), "`"$Output\client-$Cycle.log`""
}
$offsets = @(); $apartments = @{}
function Start-App([int] $Cycle) {
  Remove-Item $env:POLYVIBE_SHELL_REPORT -ErrorAction SilentlyContinue
  $script:process = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app-$Cycle.log" -RedirectStandardError "$Output\app-$Cycle.err.log"
  $null = $script:process.Handle
  $until = (Get-Date).AddSeconds(60)
  while ((Get-Date) -lt $until -and -not $process.HasExited) { $process.Refresh(); if ($process.MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 200 }
  Start-Sleep -Seconds 3
}
function Running { @(Get-ChildItem $bin -Filter 'running-*').Count }
function Wait-Running([int] $Count, [int] $Seconds) {
  $until = (Get-Date).AddSeconds($Seconds)
  while ((Running) -lt $Count -and (Get-Date) -lt $until -and -not $process.HasExited) { Start-Sleep -Milliseconds 200 }
}
# By its name: the shortcuts' numbers follow the last activity.
function Open-Session([string] $Name) {
  foreach ($try in 1..6) {
    if ($process.HasExited) { return $false }
    try {
      $window = $A::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
      foreach ($row in $window.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))) {
        if ($row.Current.Name -notlike "*$Name*") { continue }
        $pattern = $null
        if ($row.TryGetCurrentPattern([System.Windows.Automation.ScrollItemPattern]::Pattern, [ref] $pattern)) { $pattern.ScrollIntoView(); Start-Sleep -Milliseconds 150 }
        $r = $row.Current.BoundingRectangle
        if ($r.IsEmpty) { continue }
        [Lab]::Click($r.X + $r.Width / 2, $r.Y + $r.Height / 2); Start-Sleep -Milliseconds 350
        return $true
      }
    } catch { Write-Host "open ${Name}: $($_.Exception.Message)" }
    Start-Sleep -Milliseconds 400
  }
  Write-Host "no row $Name"; return $false
}
function Logged([string] $Text) { @(Select-String -Path "$data\Logs\app.jsonl" -Pattern $Text -SimpleMatch -ErrorAction SilentlyContinue).Count }
function Watch([int] $Milliseconds) { [void]$process.WaitForExit($Milliseconds) }
if ($env:LAB_MODE) {
  $since = Get-Date; $stop = $since.AddSeconds(780); $cycle = 0; $crashed = $false; $spot = $null; $answered = 0; $waits = 0; $made = 0; $emptied = 0
  Copy-Item $data "$root\pristine-data" -Recurse; Copy-Item $home905 "$root\pristine-codex" -Recurse
  while ((Get-Date) -lt $stop) {
    $cycle += 1
    Get-ChildItem $bin -Filter 'running-*' | Remove-Item -Force
    Start-App $cycle; if (-not $mta) { Maximize-All }; Front
    $at = Get-Date
    try { $kind = "$((Get-Content -Raw $env:POLYVIBE_SHELL_REPORT | ConvertFrom-Json).apartment)" } catch { $kind = 'unknown' }
    $apartments[$kind] = 1 + $apartments[$kind]
    if ($Scenario -like '*-uia*') { Start-Client $cycle }
    if ($env:LAB_MODE -eq 'replay') {
      $n = 0
      foreach ($name in 'Coordinator', 'Codex 1', 'Codex 2') { $n += 1; [void](Open-Session $name); Start-Sleep -Milliseconds (400 * $slow); Send '^+r' 300; Wait-Running $n (15 * $slow); Start-Sleep -Milliseconds 800 }
      # Its question is known ten seconds after the start: the cards of the first three alone.
      Start-Sleep -Seconds 9
      [void](Open-Session 'Codex 3'); Start-Sleep -Milliseconds (400 * $slow); Send '^+r' 300
      Start-Sleep -Milliseconds 2500
      if ($cycle -le 3) { Save-Screen "cards-$cycle" }
      $spot = $null
      $spot = Card-Spot
      if ($spot) {
        foreach ($n in 1..14) {
          $before = Logged 'request.answered'
          if ($process.HasExited -or $before -ge 3) { break }
          if ($n % 4 -eq 0) { $found = Card-Spot; if ($found) { $spot = $found } }
          # A click lost, the pointer moves a little and tries again, as a hand does.
          [Lab]::Click($spot[0] + 2 * ($n % 3), $spot[1] + ($n % 2)); Watch ($slow * (850 + 100 * ($cycle % 4)))
        }
        if ((Logged 'request.answered') -ge 3) { $emptied += 1 }
        # The pointer stays, goes over the rows, or leaves.
        if ($cycle % 3 -eq 1) { foreach ($y in 0..12) { [void][Lab]::SetCursorPos(130, 180 + 30 * $y); Watch 120 } }
        if ($cycle % 3 -eq 2) { [void][Lab]::SetCursorPos(700, 300) }
      }
      Watch 4000
    } else {
      # The pointer over the rows while the coordinator's two children come into the list.
      if ($mta) { Send '^1' 600; Send '^+r' 300; Wait-Running 1 15; Watch (1000 + 700 * ($cycle % 8)); Start-Client $cycle } else { [void](Open-Session 'Coordinator'); Send '^+r' 300 }
      foreach ($i in 0..70) { if ($process.HasExited) { break }; if ($cycle % 3) { [void][Lab]::SetCursorPos(130, 180 + 12 * ($i % 20)) }; Watch 180 }
      Watch 4000
    }
    if ($cycle -le 3) { Save-Screen "after-$cycle" }
    if (-not $process.HasExited) { try { if (Has-Web) { $webs += 1 } } catch { Write-Host "modules: $($_.Exception.Message)" } }
    $log = "$data\Logs\app.jsonl"
    $answered += @(Select-String -Path $log -Pattern 'request.answered' -SimpleMatch -ErrorAction SilentlyContinue).Count
    $waits += @(Select-String -Path $log -Pattern 'session.quotaWait"' -SimpleMatch -ErrorAction SilentlyContinue).Count
    $made += @(Select-String -Path $log -Pattern 'childCreated' -SimpleMatch -ErrorAction SilentlyContinue).Count
    Say "cycle $cycle, agents $(Running), answered $answered, emptied $emptied, waits $waits, children $made, web $webs"
    if ($process.HasExited -and $mta) {
      # The witness: where a window in the other apartment dies, launch after launch.
      $limit = (Get-Date).AddSeconds(6)
      do { Start-Sleep -Seconds 1; $said = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $at } -MaxEvents 1 -ErrorAction SilentlyContinue } until ($said -or (Get-Date) -gt $limit)
      $where = if ($said) { "$($said.Properties[3].Value) $($said.Properties[6].Value) +$($said.Properties[7].Value)" } else { "none, exit 0x{0:X8}" -f $process.ExitCode }
      $offsets += $where; Write-Host "  died: $where"
    } elseif ($process.HasExited) { $crashed = $true; break }
    # Ended all at once, the host too, then the same data again.
    Stop-Process -Name Polyvibe, codex, msedgewebview2 -Force -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -like '*fake_codex*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 800
    foreach ($pair in @(@($data, 'pristine-data'), @($home905, 'pristine-codex'))) {
      Remove-Item $pair[0] -Recurse -Force -ErrorAction SilentlyContinue
      Copy-Item "$root\$($pair[1])" $pair[0] -Recurse -Force
    }
  }
  Write-Host "APARTMENTS $(($apartments.GetEnumerator() | ForEach-Object { "$($_.Key) x$($_.Value)" }) -join ', ')"
  if ($mta) { python (Join-Path $PSScriptRoot 'where.py') $dumps; Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $since } -ErrorAction SilentlyContinue | ForEach-Object { "$($_.Properties[3].Value) $($_.Properties[6].Value) +$($_.Properties[7].Value)" } | Group-Object | ForEach-Object { Write-Host "EVENTS $($_.Count) x $($_.Name)" } }
  $offsets | Group-Object | Sort-Object Count -Descending | ForEach-Object { Write-Host "OFFSET $($_.Count) x $($_.Name)" }
  Get-ChildItem $Output -Filter 'client-*.log' | Select-Object -First 4 | ForEach-Object { Write-Host "CLIENT $($_.Name) $(Get-Content $_.FullName -Tail 1)" }
  Write-Host "REPLAYED $cycle cycles, answered $answered, emptied $emptied, waits $waits, children $made, web $webs"
  if ($crashed) { Write-Host ('CRASHED in cycle {0}, exit code 0x{1:X8}, {2:N1} s after the launch' -f $cycle, $process.ExitCode, ((Get-Date) - $at).TotalSeconds); Show-Crash; exit 1 }
  Write-Host 'ALIVE'
  Get-Content "$data\Logs\app.jsonl" -Tail 30 -ErrorAction SilentlyContinue
  exit 0
}
$since = Get-Date
$process = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app.log" -RedirectStandardError "$Output\app.err.log"
$null = $process.Handle
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline -and -not $process.HasExited) { $process.Refresh(); if ($process.MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 300 }
Start-Sleep -Seconds 5
function Maximize {
  foreach ($window in $A::RootElement.FindAll('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))) {
    try { $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).SetWindowVisualState('Maximized') } catch { Write-Host "maximize: $($_.Exception.Message)" }
  }
}
Maximize
Front; Save-Screen 'started'
# Until the six agents run: a key sent too early is lost.
$until = (Get-Date).AddSeconds(90)
while (@(Get-ChildItem $bin -Filter 'running-*').Count -lt 6 -and (Get-Date) -lt $until -and -not $process.HasExited) {
  Front
  foreach ($n in 1..6) { Send "^$n" 500; Send '^+r' 1200 }
}
Write-Host "agents running: $(@(Get-ChildItem $bin -Filter 'running-*').Count)"
Say 'launched'
Save-Screen 'launched'
Send '^1' 500
if ($Scenario -like 'trace*' -and -not $process.HasExited) {
  if ($Scenario -eq 'trace-terminal') { Front; Send '%+t' 1500 }
  if ($Scenario -eq 'trace-quiet') { Get-Process python*, codex -ErrorAction SilentlyContinue | Stop-Process -Force; Start-Sleep 5 }
  Save-Screen 'traced'
  $cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
  if (-not (Test-Path $cdb)) { throw 'no cdb' }
  Add-Type -Namespace Lab -Name Break -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool DebugBreakProcess(IntPtr h);'
  # The debugger stays attached: it forgets the first snapshot when it leaves. It reads its next
  # commands from the file each time the application is stopped.
  Set-Content "$root\commands.txt" ".symopt+ 0x4`n!htrace -enable`n!htrace -snapshot`ng`n!handle 0 0`n!htrace -diff`nlm`nqd`n" -Encoding ascii
  Say 'before'
  $d = Start-Process $cdb -PassThru -WindowStyle Hidden -RedirectStandardInput "$root\commands.txt" -RedirectStandardOutput "$Output\handles-2.txt" -ArgumentList '-p', $process.Id, '-y', "`"srv*$root\symbols*https://msdl.microsoft.com/download/symbols`""
  Start-Sleep -Seconds 11
  Say 'traced to'
  [void][Lab.Break]::DebugBreakProcess($process.Handle)
  if (-not $d.WaitForExit(240000)) { Write-Host 'too long'; $d.Kill() }
  Say 'after'
  python (Join-Path $PSScriptRoot 'stacks.py') "$Output\handles-2.txt"
  $Seconds = 1
}
$end = (Get-Date).AddSeconds($Seconds); $round = 0; $said = Get-Date
while ((Get-Date) -lt $end -and -not $process.HasExited) {
  $round += 1
  switch ($Scenario) {
    'menus' {
      Front
      foreach ($name in 'File', 'View', 'Session', 'Web', 'Help') {
        if ($process.HasExited) { break }
        try {
          $item = Find $name ([System.Windows.Automation.ControlType]::MenuItem)
          if (-not $item) { Write-Host "no menu $name"; continue }
          $item.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern).Expand()
          # Left open while the coordinator creates sessions: the bar is built again under it.
          Start-Sleep -Milliseconds 1500
          if ($round -le 3) { Save-Screen "menu-$round-$name" }
          if ($name -eq 'View') { Send '{DOWN}{DOWN}{DOWN}{DOWN}{DOWN}{DOWN}{ENTER}' 500 } else { Send '{DOWN}{DOWN}' 300 }
        } catch { Write-Host "menu ${name}: $($_.Exception.Message)" }
        Send '{ESC}' 100; Send '{ESC}' 100
      }
    }
    'settings' {
      Front
      try {
        $button = Find 'Settings' ([System.Windows.Automation.ControlType]::Button)
        if ($button) { $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() } else { Write-Host 'no Settings button' }
      } catch { Write-Host "settings: $($_.Exception.Message)" }
      Start-Sleep -Milliseconds 1500
      foreach ($page in 'General', 'Conversation', 'Requests', 'Codex', 'Prompt Templates', 'Privacy', 'Coordination', 'Worktrees', 'Voice') {
        if ($process.HasExited) { break }
        try {
          foreach ($type in 'ListItem', 'Button', 'Text') {
            $row = Find $page ([System.Windows.Automation.ControlType]::$type)
            if ($row) { break }
          }
          if (-not $row) { if ($round -eq 1) { Write-Host "no page $page" }; continue }
          $pattern = $null
          if ($row.TryGetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern, [ref] $pattern)) { $pattern.Select() }
          elseif ($row.TryGetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern, [ref] $pattern)) { $pattern.Invoke() }
          elseif ($round -eq 1) { Write-Host "page ${page}: no pattern" }
          Start-Sleep -Milliseconds 500
          if ($round -eq 1) { Save-Screen "settings-$page" }
        } catch { Write-Host "page ${page}: $($_.Exception.Message)" }
      }
      # Its window alone is closed, and only when there are two.
      $all = $A::RootElement.FindAll('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
      foreach ($window in $all) {
        if ($all.Count -gt 1 -and $window.Current.Name -like '*Settings*') { try { $window.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).Close() } catch { Write-Host "close: $($_.Exception.Message)" } }
      }
      Start-Sleep -Milliseconds 500
    }
    'select' { Front; foreach ($n in 1..9) { Send "^$n" 500 } }
    'terminal' { Front; foreach ($n in 1..4) { Send '%+t' 1200 } }
    'drawer' { Front; foreach ($n in 1..4) { Send '^+j' 1200 } }
    'ask-keyboard' { Front; Send '%+p' 500; Send '{ENTER}' 700 }
    { $_ -in 'ask-click', 'ask-host' } {
      Front
      if (Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button)) { $script:answers += 1; if ($script:answers -le 3) { Save-Screen "answered-$($script:answers)" } }
      Start-Sleep -Milliseconds 700
    }
    'ask-quota-usage' {
      # The usage stays open while the figures change; closed and opened again from time to time.
      Front
      try {
        $b = Usage-Button
        if ($b) { $r = $b.Current.BoundingRectangle; [Lab]::Click($r.X + $r.Width / 2, $r.Y + $r.Height / 2); $script:answers += 1 } elseif ($round -le 2) { Write-Host 'no usage button' }
      } catch { Write-Host "usage: $($_.Exception.Message)" }
      Start-Sleep -Milliseconds 1200
      if ($round -le 4 -or $round % 6 -eq 5) { Save-Screen "usage-$round" }
      Start-Sleep -Seconds 5
      if ($round % 2 -eq 0) { Send '{ESC}' 300; [void](Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button)) }
    }
    'ask-quota-mixed' {
      # What the tester did about the same time: the cards answered, the rows, the usage.
      Front
      try {
        $skip = Find 'Skip' ([System.Windows.Automation.ControlType]::Button)
        if ($skip) { Point-At $skip; Start-Sleep -Milliseconds (200 + 500 * ($round % 3)); if (Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button)) { $script:answers += 1 } }
      } catch { Write-Host "mixed: $($_.Exception.Message)" }
      if ($round % 2) { Click-Row $round } else { Send '%+p' 200; Send '{ENTER}' 200 }
      if ($round % 4 -eq 0) { try { $b = Usage-Button; if ($b) { $r = $b.Current.BoundingRectangle; [Lab]::Click($r.X + $r.Width / 2, $r.Y + $r.Height / 2); Start-Sleep -Milliseconds 900; if ($round -le 12) { Save-Screen "mixed-$round" }; Send '{ESC}' 100 } } catch { Write-Host "mixed: $($_.Exception.Message)" } }
      Start-Sleep -Milliseconds 200
    }
    'ask-quota-hover' {
      # The pointer rests on what has a tooltip while it is drawn again, and on the rows.
      Front
      try { $b = Usage-Button; if ($b) { Point-At $b; Start-Sleep -Milliseconds 1500; if ($round -le 3) { Save-Screen "hover-$round" } } } catch { Write-Host "hover: $($_.Exception.Message)" }
      try {
        $skip = Find 'Skip' ([System.Windows.Automation.ControlType]::Button)
        if ($skip) { Point-At $skip; Start-Sleep -Milliseconds 1300; if (Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button)) { $script:answers += 1 } }
      } catch { Write-Host "hover: $($_.Exception.Message)" }
      Click-Row $round; Start-Sleep -Milliseconds 400
    }
    'ask-quota-relaunch' {
      # Ended at once, as a crash does, and launched again while the limit still holds.
      Front
      for ($i = 0; $i -lt 14 -and -not $process.HasExited; $i++) { if (Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button)) { $script:answers += 1 }; if ($i % 4 -eq 0) { Send "^$(1 + $i / 4)" 200; Send '^+r' 300 }; Start-Sleep -Milliseconds 800 }
      if (-not $process.HasExited -and $round -lt 5) {
        $process.Kill(); $process.WaitForExit()
        Get-Process codex, python -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$bin*" -or $_.Name -eq 'codex' } | Stop-Process -Force -ErrorAction SilentlyContinue
        $process = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app-$round.log" -RedirectStandardError "$Output\app-$round.err.log"
        $null = $process.Handle; Start-Sleep -Seconds 6
        Maximize; Say "launched again $round"; Save-Screen "again-$round"
      }
    }
    'ask-rows' {
      Front; Click-Row $round
      if ($round % 3 -eq 0 -and (Click-One 'Skip' ([System.Windows.Automation.ControlType]::Button))) { $script:answers += 1 }
      Start-Sleep -Milliseconds 300
    }
    default { Start-Sleep -Seconds 3; if ($round % 3 -eq 0) { Send "^$(1 + $round % 6)" } }
  }
  if ($round -eq 1) { Save-Screen 'round-1' }
  if (((Get-Date) - $said).TotalSeconds -ge 10) { $said = Get-Date; Say "round $round" }
}
$crashed = $process.HasExited
Write-Host "cards clicked: $($script:answers)"
foreach ($name in 'quotaWait', 'quotaResumed') {
  $lines = @(Select-String -Path "$data\Logs\app.jsonl" -Pattern ('session.' + $name + '"') -SimpleMatch -ErrorAction SilentlyContinue)
  Write-Host ($name + ': ' + $lines.Count)
}
if ($crashed) {
  Write-Host ('CRASHED after round {0}, exit code 0x{1:X8}, {2:N0} s after launch' -f $round, $process.ExitCode, ((Get-Date) - $since).TotalSeconds)
  Show-Crash
} else { Write-Host "ALIVE after $round rounds" }
Save-Screen 'end'
Get-Content "$Output\app.err.log" -Tail 30
Write-Host '== quota'; Select-String -Path "$data\Logs\app.jsonl" -Pattern 'quota|limitReached|effort' | ForEach-Object { $_.Line.Substring(0, [Math]::Min(200, $_.Line.Length)) } | Select-Object -Last 40
Write-Host '== app.jsonl'; Get-Content "$data\Logs\app.jsonl" -Tail 25 -ErrorAction SilentlyContinue
Write-Host '== agents'; Get-ChildItem $bin -Filter 'agent-*.log' | ForEach-Object { Write-Host "-- $($_.Name)"; Get-Content $_.FullName -Tail 6 | ForEach-Object { $_.Substring(0, [Math]::Min(500, $_.Length)) } }
Stop-Process -Name Polyvibe, codex -Force -ErrorAction SilentlyContinue
if ($crashed) { exit 1 }
