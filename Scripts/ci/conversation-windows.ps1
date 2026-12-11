# The conversation view on Windows (#495), in the runner's desktop session: the window shows a
# made-up conversation of 2,000 messages (`ConversationSample`) in its TextBlock, writes how long
# its page took (`POLYVIBE_CONVERSATION_REPORT`), and is screenshotted. Its checks fail the job.
#
# Usage: conversation-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null

# Windows' own folders only on its PATH, as on a machine without Swift.
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"

$data = Join-Path $env:RUNNER_TEMP 'polyvibe-conversation-data'
Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
New-Item -ItemType Directory $data | Out-Null
$env:VIBE_DATA_DIRECTORY = $data
$report = Join-Path $Output 'report.json'
Remove-Item -Force $report -ErrorAction SilentlyContinue
$env:POLYVIBE_CONVERSATION_REPORT = $report
$env:POLYVIBE_CONVERSATION_MESSAGES = '2000'

$process = Start-Process -FilePath $Executable -PassThru `
  -RedirectStandardOutput (Join-Path $Output 'run.log') `
  -RedirectStandardError (Join-Path $Output 'run.err.log')
$deadline = (Get-Date).AddMinutes(4)
while (-not $process.HasExited -and (Get-Date) -lt $deadline -and -not (Test-Path $report)) {
  Start-Sleep -Milliseconds 200
}
Start-Sleep -Seconds 3

$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
$bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
$bitmap.Save((Join-Path $Output 'screenshot.png'), [System.Drawing.Imaging.ImageFormat]::Png)
$graphics.Dispose()
$bitmap.Dispose()

if (-not $process.HasExited) {
  $process.CloseMainWindow() | Out-Null
  if (-not $process.WaitForExit(30000)) { Stop-Process -Id $process.Id -Force }
}
Get-Content (Join-Path $Output 'run.log'), (Join-Path $Output 'run.err.log') -Tail 20 -ErrorAction SilentlyContinue

$failed = $false
function Test-That([string] $Description, [scriptblock] $Condition) {
  $holds = $false
  try { $holds = [bool] (& $Condition) } catch { "  ($($_.Exception.Message))" }
  if ($holds) { "OK: $Description" } else { "FAILED: $Description"; $script:failed = $true }
}

$content = $null
try { $content = Get-Content -Raw $report -ErrorAction Stop | ConvertFrom-Json } catch { }
if (-not $content) {
  'FAILED: no report written'
  exit 1
}
Get-Content $report
Test-That '2,000 messages read into the model' { $content.messages -eq 2000 -and $content.blocks -gt 1000 }
Test-That 'its last page written: 60 blocks and the line over them' { $content.shownBlocks -eq 61 }
Test-That 'opened in under two seconds: read, written and drawn' {
  ($content.readMilliseconds + $content.writtenMilliseconds + $content.idleMilliseconds) -lt 2000 }
Test-That 'a page of earlier messages added above' { $content.shownAfterEarlier -eq 121 }
if ($failed) { exit 1 }
