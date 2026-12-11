# What a UI Automation client does to the window (#756), measured: the proof executable is launched
# once per request, in each COM apartment (`mta`, as swift-winui starts it; `sta`, the redirection
# of CWinUIApartment) and with each window (`minimal`: a text and a button; `proof`: the proof
# window, list, scroll views and text field; `terminal`: the same with its Terminal panel), and one
# request of uia-client-windows.ps1 is made from outside the process. Each run records whether the
# window survived, its exit code, the client's answer, the apartment the window reported and
# Windows' crash report (Application Error). A crash dump is read with cdb when Windows' debugger
# is installed. A second instance is launched too, which must hand its activation to the first and
# quit. Writes uia-probe.json and a table in the job's summary.
#
# With -Check, the step fails unless, in the single-threaded apartment (the application's own
# since #756), every request was answered and left the window alive, the main thread was an STA,
# the terminal's text was read through its text pattern, and a second instance quit. The
# multi-threaded runs are measured only: they show swift-winui's apartment still kills the window.
#
# Usage: uia-probe-windows.ps1 -Executable <Polyvibe.exe> -Output <folder> [-Check]
#          [-Apartments mta,sta] [-Windows minimal,proof,terminal] [-Requests handle,...]
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [string[]] $Apartments = @('mta', 'sta'),
  [string[]] $Windows = @('minimal', 'proof', 'terminal'),
  [string[]] $Requests = @('handle', 'focused', 'point', 'children', 'descendants', 'text'),
  [switch] $Check
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$client = Join-Path $PSScriptRoot 'uia-client-windows.ps1'
$windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$marker = 'POLYVIBE-A11Y-LATE'

# Crash dumps of the executable, for cdb.
$dumps = Join-Path $Output 'dumps'
New-Item -ItemType Directory -Force $dumps | Out-Null
$localDumps = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\Polyvibe.exe'
try {
  New-Item -Force $localDumps | Out-Null
  Set-ItemProperty $localDumps DumpFolder $dumps
  Set-ItemProperty $localDumps DumpType 1
  Set-ItemProperty $localDumps DumpCount 50
} catch { Write-Host "No crash dumps: $_" }
$cdb = @(
  "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe",
  "$env:ProgramFiles\Windows Kits\10\Debuggers\x64\cdb.exe"
) | Where-Object { Test-Path $_ } | Select-Object -First 1
Write-Host "cdb: $(if ($cdb) { $cdb } else { 'not installed' })"
$dumpsRead = @{}

function Set-WindowEnvironment([string] $Apartment, [string] $Window) {
  foreach ($name in 'POLYVIBE_PROOF_TERMINAL', 'POLYVIBE_PROOF_TERMINAL_INPUT', 'POLYVIBE_PROOF_TERMINAL_MEASURE',
    'POLYVIBE_PROOF_TERMINAL_WAIT', 'POLYVIBE_PROOF_TERMINAL_UIA', 'POLYVIBE_PROOF_MEASURE',
    'POLYVIBE_PROOF_MINIMAL') {
    Remove-Item "Env:$name" -ErrorAction SilentlyContinue
  }
  $env:POLYVIBE_APARTMENT = $Apartment
  switch ($Window) {
    'minimal' { $env:POLYVIBE_PROOF_MINIMAL = '1' }
    'terminal' {
      $env:POLYVIBE_PROOF_TERMINAL = '1'
      $env:POLYVIBE_PROOF_TERMINAL_INPUT = "cls; echo ('POLYVIBE-A11Y-' + 'LATE'); Start-Sleep 900`r"
    }
  }
}

# Launches the window and waits until it shows what the request needs. Returns the process.
function Start-Window([string] $Name, [string] $Window) {
  $log = Join-Path $Output "$Name.log"
  $errorLog = Join-Path $Output "$Name.err.log"
  # `--proof`: the proof window, which the `proof` kind names by no variable of its own; without
  # it the executable is the application (#493).
  $process = Start-Process -FilePath $Executable -ArgumentList '--proof' -PassThru -RedirectStandardOutput $log -RedirectStandardError $errorLog
  $ready = switch ($Window) { 'minimal' { 'main;' } 'proof' { 'content built' } 'terminal' { 'terminal: shown' } }
  $deadline = (Get-Date).AddSeconds(90)
  while (-not $process.HasExited -and (Get-Date) -lt $deadline) {
    $process.Refresh()
    if ($process.MainWindowHandle -ne 0 -and
      (Select-String -Path $errorLog -SimpleMatch $ready -Quiet -ErrorAction SilentlyContinue)) { break }
    Start-Sleep -Milliseconds 200
  }
  # The shell's prompt and the marker, or the window's first layouts.
  Start-Sleep -Seconds $(if ($Window -eq 'terminal') { 6 } else { 3 })
  $shell = New-Object -ComObject WScript.Shell
  $null = $shell.AppActivate($process.Id)
  Start-Sleep -Milliseconds 500
  return $process
}

function Get-Crashes([datetime] $Since, [int] $ProcessId) {
  $events = Get-WinEvent -FilterHashtable @{ LogName = 'Application'; Id = 1000; StartTime = $Since } -ErrorAction SilentlyContinue
  foreach ($event in @($events)) {
    $message = $event.Message
    if ($message -notmatch 'Polyvibe\.exe') { continue }
    # The report gives the process id in hexadecimal.
    if ($message -match 'Faulting process id\s*:?\s*0x([0-9A-Fa-f]+)' -and
      [Convert]::ToInt32($Matches[1], 16) -ne $ProcessId) { continue }
    $field = { param($label) if ($message -match "$label\s*:?\s*([^\r\n]+)") { $Matches[1].Trim() } }
    [ordered]@{
      module = & $field 'Faulting module name'
      exception = & $field 'Exception code'
      offset = & $field 'Fault offset'
      processId = & $field 'Faulting process id'
    }
  }
}

# The crashed thread's stack, from the newest dump not read yet, by cdb, once per kind of window.
function Read-Dump([string] $Key) {
  if (-not $cdb -or $dumpsRead.ContainsKey($Key)) { return $null }
  $dump = Get-ChildItem $dumps -Filter '*.dmp' -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if (-not $dump -or $dumpsRead.Values -contains $dump.FullName) { return $null }
  $dumpsRead[$Key] = $dump.FullName
  $text = Join-Path $Output "$Key.cdb.txt"
  # The thread that faulted (`.ecxr` makes it current) with its stack, then thread 0's, the
  # main thread WinUI runs on.
  # Microsoft's public symbols, for the names of XAML's and UI Automation's frames; three minutes
  # at most.
  $symbols = "srv*$env:RUNNER_TEMP\symbols*https://msdl.microsoft.com/download/symbols"
  $debugger = Start-Process -FilePath $cdb -PassThru -WindowStyle Hidden -RedirectStandardOutput $text `
    -ArgumentList @('-z', "`"$($dump.FullName)`"", '-y', "`"$symbols`"", '-c', '"~.; .ecxr; kc 40; ~0s; kc 12; q"')
  if (-not $debugger.WaitForExit(180000)) { Stop-Process -Id $debugger.Id -Force -ErrorAction SilentlyContinue }
  $lines = Get-Content $text -ErrorAction SilentlyContinue
  $thread = ($lines | Select-String -Pattern '^\.\s+\d+\s+Id:' | Select-Object -First 1)
  return [ordered]@{
    dump = $dump.Name
    faultingThread = if ($thread) { "$thread".Trim() } else { $null }
    file = Split-Path -Leaf $text
  }
}

$runs = @()
foreach ($apartment in $Apartments) {
  foreach ($window in $Windows) {
    foreach ($request in $Requests) {
      if ($request -eq 'text' -and $window -ne 'terminal') { continue }
      $name = "uia-$apartment-$window-$request"
      Write-Host "== $name"
      Set-WindowEnvironment $apartment $window
      $since = (Get-Date).AddSeconds(-1)
      $process = Start-Window $name $window
      $run = [ordered]@{ apartment = $apartment; window = $window; request = $request; processId = $process.Id }
      $process.Refresh()
      $run.started = -not $process.HasExited -and $process.MainWindowHandle -ne 0
      $answer = Join-Path $Output "$name.json"
      if ($run.started) {
        $child = Start-Process -FilePath $windowsPowerShell -PassThru -WindowStyle Hidden -ArgumentList @(
          '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $client,
          '-Request', $request, '-ProcessId', $process.Id, '-Output', $answer, '-Marker', $marker)
        if (-not $child.WaitForExit(90000)) {
          Stop-Process -Id $child.Id -Force -ErrorAction SilentlyContinue
          $run.client = @{ ok = $false; error = 'the client did not answer within 90 s' }
        } elseif (Test-Path $answer) {
          $run.client = Get-Content -Raw $answer | ConvertFrom-Json
        } else {
          $run.client = @{ ok = $false; error = "the client wrote nothing (exit $($child.ExitCode))" }
        }
        # #787's report: the client returns, the window dies a second or two later.
        Start-Sleep -Seconds 5
        $process.Refresh()
      }
      $run.alive = -not $process.HasExited
      if ($process.HasExited) { $run.exitCode = '0x{0:X8}' -f $process.ExitCode }
      $apartmentLine = Select-String -Path (Join-Path $Output "$name.err.log") -SimpleMatch 'apartment:' -ErrorAction SilentlyContinue |
        Select-Object -Last 1
      if ($apartmentLine) { $run.apartmentReported = ("$($apartmentLine.Line)" -replace '^.*apartment:\s*', '') }
      if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
      Start-Sleep -Seconds 1
      if (-not $run.alive) {
        # Windows' crash report and dump are written a moment after the process is gone.
        Start-Sleep -Seconds 3
        $run.crashes = @(Get-Crashes $since $process.Id)
        $dump = Read-Dump "uia-$apartment-$window"
        if ($dump) { $run.dump = $dump }
      }
      $runs += [pscustomobject] $run
      Write-Host ($run | ConvertTo-Json -Depth 5 -Compress)
    }
  }
}

# A second launch while one runs: WinUIBackend hands its activation to the first instance and
# waits for it on the main thread, then quits — a wait that must not hang in either apartment.
$instances = @()
foreach ($apartment in $Apartments) {
  $name = "second-instance-$apartment"
  Write-Host "== $name"
  Set-WindowEnvironment $apartment 'minimal'
  $first = Start-Window "$name-first" 'minimal'
  $second = Start-Process -FilePath $Executable -ArgumentList '--proof' -PassThru `
    -RedirectStandardOutput (Join-Path $Output "$name-second.log") -RedirectStandardError (Join-Path $Output "$name-second.err.log")
  $quit = $second.WaitForExit(45000)
  $first.Refresh()
  $instance = [ordered]@{
    apartment = $apartment
    secondQuit = $quit
    secondExitCode = if ($quit) { '0x{0:X8}' -f $second.ExitCode } else { $null }
    firstAlive = -not $first.HasExited
  }
  foreach ($process in $first, $second) {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
  }
  $instances += [pscustomobject] $instance
  Write-Host ($instance | ConvertTo-Json -Compress)
  Start-Sleep -Seconds 1
}
foreach ($name in 'POLYVIBE_APARTMENT', 'POLYVIBE_PROOF_MINIMAL', 'POLYVIBE_PROOF_TERMINAL', 'POLYVIBE_PROOF_TERMINAL_INPUT') {
  Remove-Item "Env:$name" -ErrorAction SilentlyContinue
}

[ordered]@{ runs = $runs; secondInstance = $instances } | ConvertTo-Json -Depth 6 |
  Set-Content -Path (Join-Path $Output 'uia-probe.json')

# The table, in the job's summary.
$table = @('### UI Automation client vs. the window (#756)', '',
  '| apartment | window | request | window survived | exit | client | apartment reported | crash |',
  '|---|---|---|---|---|---|---|---|')
foreach ($run in $runs) {
  $answer = if (-not $run.client) { 'not run' } elseif ($run.client.ok) {
    $parts = @()
    # `.count` alone is PowerShell's own count of any object.
    if ($run.client.PSObject.Properties['count']) { $parts += "$($run.client.count) elements" }
    if ($null -ne $run.client.element) { $parts += "$($run.client.element)" }
    if ($null -ne $run.client.documentHasMarker) { $parts += "marker read: $($run.client.documentHasMarker)" }
    'ok ' + ($parts -join '; ')
  } else { "$($run.client.error)" }
  $crash = @($run.crashes | Where-Object { $_ } | ForEach-Object { "$($_.module) $($_.exception) +$($_.offset)" }) -join '; '
  $reported = if ($run.apartmentReported) { $run.apartmentReported -replace '\|', '/' } else { '' }
  $table += "| $($run.apartment) | $($run.window) | $($run.request) | $($run.alive) | $($run.exitCode) | $($answer -replace '\|', '/') | $reported | $crash |"
}
$table += ''
$table += '| apartment | second instance quit | its exit | first still open |'
$table += '|---|---|---|---|'
foreach ($instance in $instances) {
  $table += "| $($instance.apartment) | $($instance.secondQuit) | $($instance.secondExitCode) | $($instance.firstAlive) |"
}
$table | Out-Host
if ($env:GITHUB_STEP_SUMMARY) { $table | Add-Content -Path $env:GITHUB_STEP_SUMMARY }

if (-not $Check) { exit 0 }
$failures = @()
foreach ($run in @($runs | Where-Object { $_.apartment -eq 'sta' })) {
  $label = "sta $($run.window) $($run.request)"
  if (-not $run.started) { $failures += "${label}: the window did not start" ; continue }
  if (-not $run.alive) { $failures += "${label}: the window died ($($run.exitCode))" }
  if (-not $run.client.ok) { $failures += "${label}: $($run.client.error)" }
  if ($run.window -ne 'minimal' -and "$($run.apartmentReported)" -notmatch '"atWindow":"MainSTA"') {
    $failures += "${label}: the main thread was not the main STA: $($run.apartmentReported)"
  }
  if ($run.client.ok -and $run.client.PSObject.Properties['elementProcessId'] -and
    [int] $run.client.elementProcessId -ne $run.processId) {
    $failures += "${label}: the answer came from another process: $($run.client.element)"
  }
  if ($run.request -eq 'text' -and
    -not ($run.client.documentHasMarker -and "$($run.client.markerLine)".Contains($marker))) {
    $failures += "${label}: the terminal's text was not read through its text pattern"
  }
}
foreach ($instance in @($instances | Where-Object { $_.apartment -eq 'sta' })) {
  if (-not $instance.secondQuit -or $instance.secondExitCode -ne '0x00000000' -or -not $instance.firstAlive) {
    $failures += "second instance: $($instance | ConvertTo-Json -Compress)"
  }
}
foreach ($failure in $failures) { Write-Host "::error title=UI Automation (#756)::$failure" }
if ($failures.Count -gt 0) { exit 1 }
