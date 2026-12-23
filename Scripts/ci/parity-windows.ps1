# What the sidebar and the shell added (#493, #494), in the real window, on the sessions a Mac
# wrote: a stopped session's composer, the question before quitting, a session's icon and theme, the
# automatic archive's page, a question of the settings left without an answer (`ParityProof`). Each step is checked from the report and screenshotted;
# the application then quits by its menu's command.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("parity-" + [guid]::NewGuid())
New-Item -ItemType Directory $data | Out-Null
$repository = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
Copy-Item (Join-Path $repository 'Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json') (Join-Path $data 'sessions.json')
$process = $null
function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "parity-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:POLYVIBE_PARITY_REPORT = Join-Path $Output 'report.json'
  Remove-Item $env:POLYVIBE_PARITY_REPORT -ErrorAction SilentlyContinue
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  foreach ($step in @('stopped', 'question', 'cancelled', 'icon', 'theme', 'archive', 'confirm', 'kept')) {
    $deadline = (Get-Date).AddSeconds($(if ($step -eq 'stopped') { 240 } else { 30 }))
    $matched = $false
    $report = $null
    while ((Get-Date) -lt $deadline) {
      if ($process.HasExited) {
        Get-Content (Join-Path $Output 'app.err.log') -Tail 40
        "Last report: $($report | ConvertTo-Json -Compress)"
        throw "The application ended at $step, exit code $($process.ExitCode)"
      }
      try {
        $report = Get-Content $env:POLYVIBE_PARITY_REPORT -Raw -Encoding UTF8 | ConvertFrom-Json
        $stages = switch ($step) { 'icon' { 'appearance' } 'theme' { 'theme' } default { '' } }
        $answer = if ($step -in @('stopped', 'question')) { -1 } else { 2 }
        $matched = $report.step -eq $step -and $report.shown -and $report.placeholder -and -not $report.editable -and
          $report.question -eq ($step -eq 'question') -and $report.answer -eq $answer -and
          (@($report.stages) -join ',') -eq $stages -and $report.settingsQuestion -eq ($step -eq 'confirm') -and
          $report.settingsAnswer -eq $(if ($step -eq 'kept') { 1 } else { -1 })
        if ($matched -and $step -eq 'archive') {
          $matched = $report.page -eq 'archiveRules' -and
            (@($report.sections) -join ',') -eq 'head,rules,protections,notice'
        }
      } catch { $matched = $false }
      if ($matched) { break }
      Start-Sleep -Milliseconds 100
    }
    Save-Screen $step
    if (-not $matched) { throw "The window did not reach the step ${step}: $($report | ConvertTo-Json -Compress)" }
    "OK: $step"
  }
  if (-not $process.WaitForExit(30000)) { throw 'Still running after Quit' }
  if ($process.ExitCode -ne 0) { throw "Quit ended with the exit code $($process.ExitCode)" }
  'OK: quit'
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_PARITY_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
