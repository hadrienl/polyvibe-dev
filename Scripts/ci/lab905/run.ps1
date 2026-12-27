# Lab #905: drives the published beta while fake Codex sessions reach their limit.
param([string] $Executable, [string] $Output, [string] $Scenario, [int] $Seconds = 100)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic, UIAutomationClient, UIAutomationTypes
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$root = Join-Path $env:RUNNER_TEMP 'lab905'
$bin = Join-Path $root 'bin'; $data = Join-Path $root 'data'; $home905 = Join-Path $root 'codex'; $work = Join-Path $root 'work'
New-Item -ItemType Directory -Force $bin, $home905, $work | Out-Null
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\codex.exe" (Join-Path $PSScriptRoot 'codex.cs')
Copy-Item (Join-Path $PSScriptRoot 'fake_codex.py') $bin
python (Join-Path $PSScriptRoot 'prepare.py') $data $home905 $bin $work
if ($LASTEXITCODE) { throw 'prepare failed' }
$key = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\Polyvibe.exe'
$dumps = Join-Path $root 'dumps'; New-Item -ItemType Directory -Force $dumps | Out-Null
New-Item -Force $key | Out-Null
Set-ItemProperty $key DumpFolder $dumps; Set-ItemProperty $key DumpType 1
$env:PATH = "$bin;$env:PATH"; $env:CODEX_HOME = $home905; $env:VIBE_DATA_DIRECTORY = $data
$env:LAB_PYTHON = (Get-Command python).Source
if ($Scenario -ne 'host') { $env:VIBE_TERMINAL_HOST = 'off' }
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
public static class Lab { [DllImport("user32.dll")] public static extern int GetGuiResources(IntPtr p, int f); }
'@
$A = [System.Windows.Automation.AutomationElement]
function Find([string] $Name, $Type) {
  foreach ($window in $A::RootElement.FindAll('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))) {
    $found = $window.FindFirst('Descendants', (New-Object System.Windows.Automation.AndCondition(
      (New-Object System.Windows.Automation.PropertyCondition($A::NameProperty, $Name)),
      (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, $Type)))))
    if ($found) { return $found }
  }
}
function Say([string] $What) {
  $process.Refresh()
  if (-not $process.HasExited) { Write-Host ("{0,4:N0} s {1}: {2} MB, {3} handles, {4} threads, {5} gdi, {6} user" -f ((Get-Date) - $since).TotalSeconds, $What, [int]($process.WorkingSet64/1MB), $process.HandleCount, $process.Threads.Count, [Lab]::GetGuiResources($process.Handle, 0), [Lab]::GetGuiResources($process.Handle, 1)) }
}
$since = Get-Date
$process = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app.log" -RedirectStandardError "$Output\app.err.log"
$null = $process.Handle
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline -and -not $process.HasExited) { $process.Refresh(); if ($process.MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 300 }
Start-Sleep -Seconds 5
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
  function Debug([string] $Name, [string] $Commands, [int] $Limit) {
    $d = Start-Process $cdb -PassThru -WindowStyle Hidden -RedirectStandardOutput "$Output\$Name.txt" -ArgumentList '-p', $process.Id, '-y', "`"srv*$root\symbols*https://msdl.microsoft.com/download/symbols`"", '-c', "`"$Commands`""
    if (-not $d.WaitForExit($Limit * 1000)) { Write-Host "$Name too long"; $d.Kill() }
  }
  Say 'before'
  Debug 'handles-1' '.symopt+ 0x4; !handle 0 0; !htrace -enable; !htrace -snapshot; qd' 60
  Say 'traced from'
  Start-Sleep -Seconds 12
  Say 'traced to'
  Debug 'handles-2' '!handle 0 0; !htrace -diff; lm; qd' 240
  Say 'after'
  Get-Content "$Output\handles-1.txt" | Select-String -Pattern '^\s*\d+ Handles|^\w+\s+\d+$|^Type' | ForEach-Object { Write-Host "1: $_" }
  Get-Content "$Output\handles-2.txt" | Select-String -Pattern '^\s*\d+ Handles|^\w+\s+\d+$|^Type' | ForEach-Object { Write-Host "2: $_" }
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
    default { Start-Sleep -Seconds 3; if ($round % 3 -eq 0) { Send "^$(1 + $round % 6)" } }
  }
  if ($round -eq 1) { Save-Screen 'round-1' }
  if (((Get-Date) - $said).TotalSeconds -ge 10) { $said = Get-Date; Say "round $round" }
}
$crashed = $process.HasExited
if ($crashed) {
  Write-Host ('CRASHED after round {0}, exit code 0x{1:X8}, {2:N0} s after launch' -f $round, $process.ExitCode, ((Get-Date) - $since).TotalSeconds)
  Start-Sleep -Seconds 6
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $since } -ErrorAction SilentlyContinue | Where-Object { $_.Id -in 1000, 1001, 1026 } | ForEach-Object { Write-Host "--- $($_.Id)`n$($_.Message)" }
  $dump = Get-ChildItem $dumps -Filter *.dmp | Select-Object -First 1
  $cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
  if ($dump -and (Test-Path $cdb)) {
    $text = "$Output\cdb.txt"
    $d = Start-Process $cdb -PassThru -WindowStyle Hidden -RedirectStandardOutput $text -ArgumentList '-z', "`"$($dump.FullName)`"", '-y', "`"srv*$root\symbols*https://msdl.microsoft.com/download/symbols`"", '-c', '"~.; .ecxr; kc 60; !pde.dse; ~0s; kc 60; q"'
    if (-not $d.WaitForExit(150000)) { $d.Kill() }
    Get-Content $text | Select-Object -Last 170
  }
} else { Write-Host "ALIVE after $round rounds" }
Save-Screen 'end'
Get-Content "$Output\app.err.log" -Tail 30
Write-Host '== app.jsonl'; Get-Content "$data\Logs\app.jsonl" -Tail 25 -ErrorAction SilentlyContinue
Write-Host '== agents'; Get-ChildItem $bin -Filter 'agent-*.log' | ForEach-Object { Write-Host "-- $($_.Name)"; Get-Content $_.FullName -Tail 6 | ForEach-Object { $_.Substring(0, [Math]::Min(500, $_.Length)) } }
Stop-Process -Name Polyvibe, codex -Force -ErrorAction SilentlyContinue
if ($crashed) { exit 1 }
