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

Set-AppTheme $true
$light = Measure-Run 'windows-light'
Set-AppTheme $false
$dark = Measure-Run 'windows-dark'
Set-AppTheme $true

if (-not ($light -and $dark)) { exit 1 }
