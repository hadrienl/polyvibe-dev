# The inspector of the real window (#498), on the sessions a Mac wrote: the session's usage, a
# folder's, the notes under their button, typed in, then in their own window (`InspectorProof`).
# Each step is checked from the report and screenshotted; the notes typed must be on disk.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("inspector-" + [guid]::NewGuid())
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
    $bitmap.Save((Join-Path $Output "inspector-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:POLYVIBE_INSPECTOR_REPORT = Join-Path $Output 'report.json'
  Remove-Item $env:POLYVIBE_INSPECTOR_REPORT -ErrorAction SilentlyContinue
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  foreach ($step in @('bar', 'usage', 'folder', 'notes', 'typed', 'window', 'reattached')) {
    $deadline = (Get-Date).AddSeconds($(if ($step -eq 'bar') { 240 } else { 30 }))
    $matched = $false
    $report = $null
    while ((Get-Date) -lt $deadline) {
      if ($process.HasExited) {
        Get-Content (Join-Path $Output 'app.err.log') -Tail 40
        throw "The application ended at $step, exit code $($process.ExitCode)"
      }
      try {
        $report = Get-Content $env:POLYVIBE_INSPECTOR_REPORT -Raw -Encoding UTF8 | ConvertFrom-Json
        $notes = $step -in @('notes', 'typed', 'window', 'reattached')
        $matched = $report.step -eq $step -and $report.bar -and $report.lines -gt 5 -and
          $report.usage -eq ($step -eq 'usage') -and $report.folder -eq ($step -eq 'folder') -and
          $report.notes -eq $notes -and $report.detached -eq ($step -eq 'window')
        if ($matched -and $step -in @('typed', 'window', 'reattached')) {
          $matched = $report.text -like "Polyvibe *`nhttps://example.com/498" -and $report.links -eq 1
        }
      } catch { $matched = $false }
      if ($matched) { break }
      Start-Sleep -Milliseconds 100
    }
    Save-Screen $step
    if (-not $matched) { throw "The inspector did not reach the step ${step}: $($report | ConvertTo-Json -Compress)" }
    "OK: $step"
  }
  # The application quits by itself, right after a last keystroke: the quit must write it.
  if (-not $process.WaitForExit(30000)) { throw 'Still running after its quit' }
  $written = Get-ChildItem $data -Recurse -Filter '*.txt' | Select-String -SimpleMatch 'last words' -List
  if (-not $written) { throw 'The notes typed are not on disk' }
  'OK: the notes are on disk'
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_INSPECTOR_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
