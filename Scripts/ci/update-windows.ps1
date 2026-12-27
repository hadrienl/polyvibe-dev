# An update from the application itself (#515), in WinSparkle's own windows, on the runner's own user
# and data folder, from a feed on this machine signed with a key made for the test and thrown away:
#   1. an installer changed after its signature is refused, and nothing is installed;
#   2. the next version is downloaded and accepted, the agent that runs is told of before anything
#      stops, then Polyvibe is replaced and opened again, and finds that agent, in the same host.
#
# Usage: update-windows.ps1 -Previous <setup.exe> -Next <setup.exe> -NextVersion <99.0.0> -Item <….update.json> -Port <8765> -Output <folder>
# The previous version carries the public key, and http://127.0.0.1:<port>/appcast-windows.xml as its feed.
param(
  [Parameter(Mandatory)] [string] $Previous,
  [Parameter(Mandatory)] [string] $Next,
  [Parameter(Mandatory)] [string] $NextVersion,
  [Parameter(Mandatory)] [string] $Item,
  [Parameter(Mandatory)] [int] $Port,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$app = Join-Path $env:LOCALAPPDATA 'Programs\Polyvibe'
$executable = Join-Path $app 'Polyvibe.exe'
$data = Join-Path $env:LOCALAPPDATA 'com.hadrienl.VibeManager'
if (Test-Path $app) { throw "Polyvibe is already on this machine: $app" }
# What the installer's proof left, on a runner alone.
if ($env:GITHUB_ACTIONS) { Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue }
if (Test-Path $data) { throw "Polyvibe's data are already on this machine: $data" }

$python = (Get-Command python).Source
$served = Join-Path $env:RUNNER_TEMP 'polyvibe-updates'
$project = Join-Path $env:RUNNER_TEMP 'polyvibe-update-project'
New-Item -ItemType Directory -Force "$served\good", "$served\altered", $project | Out-Null
$name = Split-Path -Leaf $Next
Copy-Item $Next "$served\good\$name"
Copy-Item $Next "$served\altered\$name"
# The same length, a few bytes changed in its middle.
$file = [IO.File]::OpenWrite("$served\altered\$name")
try {
  $file.Position = 5000000
  $file.Write([Text.Encoding]::ASCII.GetBytes('altered'), 0, 7)
} finally { $file.Dispose() }
$address = "http://127.0.0.1:$Port"
# The feed served from now on: the address of its archive, then its item, or nothing.
function Set-Feed([string] $Archives, [string] $Of) {
  Push-Location $served
  try {
    $text = if ($Of) { Get-Content -Raw $Of } else { '' }
    $text | & $python (Join-Path $PSScriptRoot 'update-feed.py') $Archives
    if ($LASTEXITCODE -ne 0) { throw 'The feed was not written' }
  } finally { Pop-Location }
}
Set-Feed $address
$server = Start-Process $python -PassThru -NoNewWindow -RedirectStandardOutput "$Output\server.out.log" -RedirectStandardError "$Output\server.log" `
  -ArgumentList '-m', 'http.server', $Port, '--bind', '127.0.0.1', '--directory', "`"$served`""

$reportPath = Join-Path $Output 'report.json'
Remove-Item $reportPath, "$reportPath.command" -ErrorAction SilentlyContinue

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "update-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
# What Windows wrote of the last programs that stopped: where, and on what exception.
function Write-Crash {
  Start-Sleep -Seconds 3
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error' } -MaxEvents 2 `
    -ErrorAction SilentlyContinue | ForEach-Object { Write-Host "$($_.TimeCreated) $($_.Message)" }
}
function Stop-Proof([string] $What) {
  Write-Crash
  Save-Screen 'failed'
  Get-Content $reportPath -Raw -ErrorAction SilentlyContinue | Write-Host
  Get-Content "$Output\server.log" -Tail 20 -ErrorAction SilentlyContinue | Write-Host
  Get-Content "$served\appcast-windows.xml" -ErrorAction SilentlyContinue | Write-Host
  foreach ($window in Get-SparkleWindow) {
    $window.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) |
      ForEach-Object { Write-Host "  $($_.Current.ControlType.ProgrammaticName) '$($_.Current.Name)'" }
  }
  throw "FAILED: $What"
}
# Waits for the report to meet `$Condition`; gives the report back. The process that writes it changes.
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 30) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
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
function Get-SparkleWindow {
  $named = New-Object System.Windows.Automation.PropertyCondition ([System.Windows.Automation.AutomationElement]::NameProperty), 'Software Update'
  @([System.Windows.Automation.AutomationElement]::RootElement.FindAll('Children', $named))
}
# Waits for a text in WinSparkle's window, then for a button of it that can be pressed, if asked.
function Wait-Sparkle([string] $What, [string] $Text, [string] $Press, [int] $Seconds = 30) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    try {
      foreach ($window in Get-SparkleWindow) {
        $shown = @($window.FindAll('Descendants', [System.Windows.Automation.Condition]::TrueCondition) |
          Where-Object { -not $_.Current.IsOffscreen })
        if (-not ($shown | Where-Object { $_.Current.Name -like "*$Text*" })) { continue }
        if (-not $Press) { Write-Host "OK: $What"; return }
        $button = $shown | Where-Object {
          $_.Current.ControlType -eq [System.Windows.Automation.ControlType]::Button -and
            $_.Current.Name -eq $Press -and $_.Current.IsEnabled } | Select-Object -First 1
        if ($button) {
          Save-Screen ($What -replace '\W+', '-')
          $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
          Write-Host "OK: $What"
          return
        }
      }
    } catch { $null = $_ <# The window changed while it was read: read again. #> }
    Start-Sleep -Milliseconds 200
  }
  Stop-Proof $What
}
function Get-Hosts { @(Get-CimInstance Win32_Process | Where-Object CommandLine -match '--terminal-host' | ForEach-Object ProcessId) }

try {
  $setup = Start-Process -FilePath $Previous -PassThru -Wait -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
  if ($setup.ExitCode -ne 0) { throw "The previous version did not install: $($setup.ExitCode)" }
  $installed = (Get-Item $executable).VersionInfo.ProductVersion
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $env:POLYVIBE_UPDATE_REPORT = $reportPath
  $process = Start-Process $executable -PassThru
  $first = Expect 'the previous version opens, and can be updated' {
    param($r) $r.version -eq $installed -and $r.updates -eq 'available' -and $r.reach -eq 'asked' } 180
  Ask "agent $project"
  $null = Expect 'an agent runs in the terminal host' {
    param($r) (@($r.running) -join ',') -eq 'Kept' -and $r.hosted -eq 1 } 60
  $hosts = Get-Hosts
  if ($hosts.Count -ne 1) { Stop-Proof "one terminal host, and not $($hosts.Count)" }

  # 1.
  Set-Feed "$address/altered" $Item
  Ask 'check'
  Wait-Sparkle 'WinSparkle offers the next version' $NextVersion 'Install update'
  Wait-Sparkle 'an installer changed after its signature is refused' 'improperly signed' 'Cancel' 120
  $null = Expect 'nothing is ready to install' {
    param($r) -not $r.ready -and -not $r.question -and $r.pid -eq $first.pid }
  if ((Get-Item $executable).VersionInfo.ProductVersion -ne $installed) { Stop-Proof 'the program is as it was' }
  'OK: the program is as it was'

  # 2.
  Set-Feed "$address/good" $Item
  Ask 'check'
  Wait-Sparkle 'WinSparkle offers it again' $NextVersion 'Install update'
  Wait-Sparkle 'the signed installer is ready' 'Ready to install' 'Install update' 120
  $null = Expect 'the running agent is told of before the update' {
    param($r) $r.question -match 'update-relaunch' -and $r.isOpen -and $r.pid -eq $first.pid -and
      (@($r.running) -join ',') -eq 'Kept' }
  Start-Sleep -Seconds 1
  Save-Screen 'relaunch'
  Ask 'answer 0'
  $null = Expect 'the next version opens by itself' {
    param($r) $r.version -eq $NextVersion -and $r.pid -ne $first.pid } 240
  $null = Expect 'it has taken the agent back' {
    param($r) (@($r.running) -join ',') -eq 'Kept' -and $r.hosted -eq 1 } 60
  Start-Sleep -Seconds 1
  Save-Screen 'next'
  if ((Get-Item $executable).VersionInfo.ProductVersion -ne $NextVersion) { Stop-Proof 'the program is the next version' }
  if ((Get-Hosts) -join ',' -ne ($hosts -join ',')) { Stop-Proof 'the terminal host is the same process' }
  'OK: the program is the next version, and the terminal host the same process'
} finally {
  Get-ChildItem $env:TEMP -Filter 'Setup Log*.txt' -ErrorAction SilentlyContinue | Copy-Item -Destination $Output
  Remove-Item Env:POLYVIBE_UPDATE_REPORT, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue
  # Stops what still runs from its folder, the host and its agent.
  if (Test-Path "$app\unins000.exe") {
    Start-Process "$app\unins000.exe" -Wait -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
  }
}
