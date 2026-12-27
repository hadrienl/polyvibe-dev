# Lab #905: drives the published beta while fake Codex sessions reach their limit.
param([string] $Executable, [string] $Output, [string] $Scenario, [int] $Seconds = 150)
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
$A = [System.Windows.Automation.AutomationElement]
function Menus {
  $window = $A::RootElement.FindFirst('Children', (New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $process.Id)))
  if (-not $window) { return @() }
  # The bar's own items only.
  @($window.FindAll('Descendants', (New-Object System.Windows.Automation.PropertyCondition($A::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem))))
}
$since = Get-Date
$process = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app.log" -RedirectStandardError "$Output\app.err.log"
$null = $process.Handle
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline -and -not $process.HasExited) { $process.Refresh(); if ($process.MainWindowHandle -ne 0) { break }; Start-Sleep -Milliseconds 300 }
Start-Sleep -Seconds 5
Front; Save-Screen 'started'
foreach ($n in 1..6) { Send "^$n" 700; Send '^+r' 1500 }
Save-Screen 'launched'
Send '^1' 500
$end = (Get-Date).AddSeconds($Seconds); $round = 0
while ((Get-Date) -lt $end -and -not $process.HasExited) {
  $round += 1
  switch ($Scenario) {
    'menus' {
      Front
      try {
        $items = Menus
        if ($round -eq 1) { Write-Host "menus: $(($items | ForEach-Object { $_.Current.Name }) -join ', ')" }
        foreach ($item in ($items | Select-Object -First 6)) {
          if ($process.HasExited) { break }
          $pattern = $item.GetCurrentPattern([System.Windows.Automation.ExpandCollapsePattern]::Pattern)
          $pattern.Expand()
          Start-Sleep -Milliseconds 1200
          if ($round -le 2) { Save-Screen "menu-$round-$($item.Current.Name)" }
          Send '{DOWN}{DOWN}{DOWN}' 600
          Send '{ESC}{ESC}' 200
        }
      } catch { Write-Host "menus: $($_.Exception.Message)" ; Send '{ESC}{ESC}' }
    }
    'settings' {
      Front; Send '^,' 1500
      foreach ($i in 1..14) { Send '{DOWN}' 400 }
      foreach ($i in 1..14) { Send '{UP}' 250 }
      if ($round -le 2) { Save-Screen "settings-$round" }
      Send '%{F4}' 700
    }
    'conversation' {
      Front
      foreach ($n in 1..9) { Send "^$n" 500; if ($n % 3 -eq 0) { Send '%+t' 400; Send '%+t' 300 }; if ($n % 4 -eq 0) { Send '^+j' 500; Send '^+j' 300 } }
      Send '^+g' 400
    }
    default { Start-Sleep -Seconds 3; if ($round % 3 -eq 0) { Send "^$(1 + $round % 6)" } }
  }
  if ($round % 8 -eq 1) { Save-Screen "round-$round"; $process.Refresh(); if (-not $process.HasExited) { Write-Host "round ${round}: $([int]($process.WorkingSet64/1MB)) MB, $($process.HandleCount) handles, $($process.Threads.Count) threads" } }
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
