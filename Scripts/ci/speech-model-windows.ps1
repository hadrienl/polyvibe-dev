# Dictation with a real model on Windows (#511), the package's tests built already: the model is
# downloaded as the application does it, then French and English are dictated, and Windows' voice is
# understood, while the firewall keeps the tests' executable from the network (the test checks that
# it reaches nothing). The runner has no microphone: missing, then refused by the privacy settings.
#
# Run from Packages\VibeManagerKit, as an administrator.
param([Parameter(Mandatory)] [string] $BinPath, [ValidateSet('small', 'large')] [string] $Variant = 'small')
$ErrorActionPreference = 'Stop'
$models = Join-Path $env:RUNNER_TEMP ("speech-models-" + [guid]::NewGuid())
$consent = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone\NonPackaged'
$rule = 'Polyvibe speech tests offline'
$names = 'VIBE_SPEECH_MODELS', 'VIBE_SPEECH_VARIANT', 'VIBE_SPEECH_PHASE', 'VIBE_SPEECH_MICROPHONE'

function Test-Speech([string] $Title, [string] $Phase, [string] $Microphone) {
  "== $Title"
  # Not set rather than empty: the tests are chosen by which are there.
  foreach ($pair in @(@('VIBE_SPEECH_PHASE', $Phase), @('VIBE_SPEECH_MICROPHONE', $Microphone))) {
    if ($pair[1]) { Set-Item "Env:$($pair[0])" $pair[1] }
    else { Remove-Item "Env:$($pair[0])" -ErrorAction SilentlyContinue }
  }
  swift test --skip-build --force-resolved-versions --build-system native --filter WhisperTests
  if ($LASTEXITCODE -ne 0) { throw "$Title failed ($LASTEXITCODE)" }
}

$profiles = Get-NetFirewallProfile | Select-Object Name, Enabled
$existed = Test-Path $consent
$before = if ($existed) { (Get-ItemProperty $consent).Value }
try {
  $env:VIBE_SPEECH_MODELS = $models
  $env:VIBE_SPEECH_VARIANT = $Variant
  Test-Speech 'The model, downloaded' 'download' 'missing'

  if (-not $existed) { New-Item -Force $consent | Out-Null }
  Set-ItemProperty $consent Value 'Deny'
  Test-Speech 'A microphone refused in the privacy settings' '' 'denied'

  $tests = Get-ChildItem $BinPath -File | Where-Object { $_.Name -like '*PackageTests*' -and $_.Extension -in '.xctest', '.exe' }
  if (-not $tests) { throw "No tests' executable in $BinPath" }
  Set-NetFirewallProfile -All -Enabled True
  foreach ($file in $tests) {
    New-NetFirewallRule -DisplayName $rule -Direction Outbound -Action Block -Program $file.FullName | Out-Null
  }
  Test-Speech 'French, English and the voice, offline' 'offline' ''
} finally {
  Remove-NetFirewallRule -DisplayName $rule -ErrorAction SilentlyContinue
  foreach ($profile in $profiles) { Set-NetFirewallProfile -Name $profile.Name -Enabled $profile.Enabled }
  if ($null -ne $before) { Set-ItemProperty $consent Value $before }
  elseif ($existed) { Remove-ItemProperty $consent Value -ErrorAction SilentlyContinue }
  else { Remove-Item $consent -ErrorAction SilentlyContinue }
  foreach ($name in $names) { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
  Remove-Item -Recurse -Force $models -ErrorAction SilentlyContinue
}
