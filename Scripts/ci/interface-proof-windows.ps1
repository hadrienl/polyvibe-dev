# The proof window of #491 on Windows, launched for real in the runner's desktop session, in light
# then dark. Each run measures itself, is screenshotted while it holds its window open, and quits on
# its own. A run that fails says so; the other still runs.
#
# Usage: interface-proof-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null

$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
Write-Host "Screen: $($screen.Width) x $($screen.Height)"

function Save-Screenshot([string] $Path) {
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

# Applications' light or dark theme, as Settings > Personalization > Colors sets it.
function Set-AppTheme([bool] $Light) {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
  New-Item -Force $key -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty $key AppsUseLightTheme ([int] $Light)
}

function Measure-Run([string] $Name) {
  $measures = Join-Path $Output "measures-$Name.json"
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  $env:POLYVIBE_PROOF_MEASURE = $measures
  $env:POLYVIBE_PROOF_HOLD = '5'
  Write-Host "== $Name"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output "run-$Name.log") `
    -RedirectStandardError (Join-Path $Output "run-$Name.err.log")
  $deadline = (Get-Date).AddMinutes(10)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  $ok = $true
  if (Test-Path $measures) {
    Start-Sleep -Seconds 1
    Save-Screenshot (Join-Path $Output "screenshot-$Name.png")
  } else {
    # What the screen shows instead: an error dialog, a window still laying out, or nothing.
    Write-Host "No measures; the screen as it is:"
    Save-Screenshot (Join-Path $Output "screenshot-$Name-no-measures.png")
    $ok = $false
  }
  if (-not $process.WaitForExit(60000)) {
    Write-Host "Still running a minute after its measures: stopped."
    Stop-Process -Id $process.Id -Force
    $ok = $false
  } elseif ($process.ExitCode -ne 0) {
    Write-Host ("Exit code: 0x{0:X8}" -f $process.ExitCode)
    $ok = $false
  }
  Get-Content (Join-Path $Output "run-$Name.log"), (Join-Path $Output "run-$Name.err.log") -Tail 40 -ErrorAction SilentlyContinue | Out-Host
  if (Test-Path $measures) { Get-Content $measures | Out-Host }
  return $ok
}

# What a screen reader does first: a UI Automation client walks the window's tree of elements
# (moreSwift/swift-cross-ui#787 crashes the application there). Not Narrator itself, which a runner
# cannot drive; the walk is the same request. It says how many elements the client saw, and whether
# the application was still alive afterwards.
function Invoke-AutomationWalk {
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
  $measures = Join-Path $Output 'measures-windows-automation.json'
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  $env:POLYVIBE_PROOF_MEASURE = $measures
  $env:POLYVIBE_PROOF_HOLD = '20'
  Write-Host "== windows-automation"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output 'run-windows-automation.log') `
    -RedirectStandardError (Join-Path $Output 'run-windows-automation.err.log')
  $deadline = (Get-Date).AddMinutes(10)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  $result = [ordered]@{ windowFound = $false; elements = 0; walkError = $null; aliveAfterWalk = $false }
  if (-not $process.HasExited) {
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $condition = New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
    $window = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $condition)
    if ($window) {
      $result.windowFound = $true
      try {
        $all = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,
          [System.Windows.Automation.Condition]::TrueCondition)
        $result.elements = $all.Count
        $names = @($all | Select-Object -First 25 | ForEach-Object {
          "$($_.Current.ControlType.ProgrammaticName) '$($_.Current.Name)'" })
        $result.firstElements = $names
      } catch {
        $result.walkError = $_.Exception.Message
      }
    }
    Start-Sleep -Seconds 5
    $result.aliveAfterWalk = -not $process.HasExited
  }
  if ($process.HasExited) {
    $result.exitCode = '0x{0:X8}' -f $process.ExitCode
  } else {
    Stop-Process -Id $process.Id -Force
  }
  $result | ConvertTo-Json | Set-Content (Join-Path $Output 'automation-walk.json')
  $result | ConvertTo-Json | Out-Host
}

Set-AppTheme $true
$light = Measure-Run 'windows-light'
Set-AppTheme $false
$dark = Measure-Run 'windows-dark'
Set-AppTheme $true
Invoke-AutomationWalk

if (-not ($light -and $dark)) { exit 1 }
