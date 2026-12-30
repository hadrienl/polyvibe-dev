# A question with answers as long as those before an update, in the 17 languages, in the real window
# (#849): each answer must be whole in its button (`QuestionsProof`). WinUI's own dialog comes first,
# whose cut answers the measure must see; last, the refusal of a conversation open in another program
# (#943). Each is screenshotted.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("questions-" + [guid]::NewGuid())
New-Item -ItemType Directory $data | Out-Null
# The sessions a Mac wrote, as in the other proofs of the window.
$repository = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Copy-Item (Join-Path $repository 'Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json') (Join-Path $data 'sessions.json')
$questions = Join-Path $PSScriptRoot 'questions.json'
$check = Join-Path $PSScriptRoot 'questions-check.py'
$names = @((Get-Content $questions -Raw -Encoding UTF8 | ConvertFrom-Json).language)
$process = $null
function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "question-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:POLYVIBE_QUESTIONS = $questions
  $env:POLYVIBE_QUESTIONS_REPORT = Join-Path $Output 'report.json'
  Remove-Item $env:POLYVIBE_QUESTIONS_REPORT -ErrorAction SilentlyContinue
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  $failures = 0
  for ($place = 0; $place -lt $names.Count; $place++) {
    $deadline = (Get-Date).AddSeconds($(if ($place -eq 0) { 240 } else { 30 }))
    $read = 0
    while ($read -le $place) {
      if ($process.HasExited) {
        Get-Content (Join-Path $Output 'app.err.log') -Tail 40
        throw "The application ended at $($names[$place]), exit code $($process.ExitCode)"
      }
      if ((Get-Date) -gt $deadline) { throw "The question in $($names[$place]) was not shown" }
      Start-Sleep -Milliseconds 100
      try {
        $report = Get-Content $env:POLYVIBE_QUESTIONS_REPORT -Raw -Encoding UTF8
        $read = @(($report | ConvertFrom-Json).readings).Count
      } catch { $null = $_ <# Not written yet, or read while it is being replaced. #> }
    }
    Save-Screen $names[$place]
    $report | python $check $place windows
    if ($LASTEXITCODE -ne 0) { $failures++ }
  }
  if ($failures) { throw "$failures question(s) with an answer that cannot be read" }
  if (-not $process.WaitForExit(30000)) { throw 'Still running after Quit' }
  if ($process.ExitCode -ne 0) { throw "Quit ended with the exit code $($process.ExitCode)" }
  'OK: quit'
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_QUESTIONS, Env:POLYVIBE_QUESTIONS_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
