# Lab #924: the tester's measure, once the simulated agents work.
param([string] $Executable, [string] $Output)
New-Item -ItemType Directory -Force $Output | Out-Null
$run = Start-Process pwsh -PassThru -WindowStyle Hidden -RedirectStandardOutput "$Output\run.log" -ArgumentList '-NoProfile', '-File', "`"$PSScriptRoot\..\lab905\run.ps1`"", '-Executable', "`"$Executable`"", '-Output', "`"$Output\run`"", '-Scenario', 'ask-quota-mixed'
$bin = "$env:RUNNER_TEMP\lab905\bin"; $until = (Get-Date).AddSeconds(150)
while ((Get-Date) -lt $until -and -not (Select-String -Quiet -Path "$Output\run.log" -Pattern 'launched:' -ErrorAction SilentlyContinue)) { Start-Sleep 1 }
"agents running: $(@(Get-ChildItem $bin -Filter 'running-*').Count)"
Get-Content -Raw "$PSScriptRoot\mesure.ps1" | powershell.exe -NoProfile -Command -
"agents running: $(@(Get-ChildItem $bin -Filter 'running-*').Count)"
Select-String -Path "$Output\run.log" -Pattern 'handles|agents running|no usage|mixed:' | ForEach-Object { $_.Line }
# At rest: the agents and what drives the window are stopped.
Stop-Process -Id $run.Id -Force
Get-Process codex, python -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep 10
"== at rest"
(Get-Content -Raw "$PSScriptRoot\mesure.ps1").Replace('$secondes = 60', '$secondes = 30') | powershell.exe -NoProfile -Command -
Get-Process Polyvibe* | Stop-Process -Force -ErrorAction SilentlyContinue
exit 0
