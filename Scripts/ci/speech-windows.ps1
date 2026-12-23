# Dictation and reading aloud in the real window (#511), with a recording in the microphone's place
# and no sound: the small model offered and downloaded for real, what was said inserted at the caret
# of the field, an answer read by Windows' voice then stopped, started again and stopped over and
# over without ending the application (#834); launched again, a microphone refused
# (`SpeechProof`). Each step is checked from the report and screenshotted.
param([Parameter(Mandatory)] [string] $Executable, [Parameter(Mandatory)] [string] $Output)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("speech-" + [guid]::NewGuid())
foreach ($folder in 'work', 'transcripts') { New-Item -ItemType Directory (Join-Path $data $folder) | Out-Null }
$fixtures = (Resolve-Path (Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibeDesktopSpeechTests\Fixtures')).Path
$variables = @{
  VIBE_DATA_DIRECTORY = Join-Path $data 'data'
  VIBE_TERMINAL_HOST = 'off'
  VIBE_ENABLE_MOCK_AGENT = 'only'
  VIBE_MOCK_TRANSCRIPT_DIRECTORY = Join-Path $data 'transcripts'
  # An agent that stays, and whose conversation is known without reading its output.
  VIBE_MOCK_BEHAVIOUR = '--hold --session-id mock-speech'
  POLYVIBE_SPEECH_FOLDER = Join-Path $data 'work'
  POLYVIBE_SPEECH_REPORT = Join-Path $Output 'report.json'
}
Add-Type -Namespace PolyvibeSpeech -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool MoveWindow(System.IntPtr window, int x, int y, int width, int height, bool repaint);
'@
function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "speech-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Test-Run([string] $Name, [string] $Recording, [string[]] $Steps) {
  $env:POLYVIBE_SPEECH_RECORDING = $Recording
  Remove-Item $env:POLYVIBE_SPEECH_REPORT -ErrorAction SilentlyContinue
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output "app-$Name.log") -RedirectStandardError (Join-Path $Output "app-$Name.err.log")
  $null = $process.Handle
  try {
    # The whole window on the runner's small screen, its composer at the bottom.
    $deadline = (Get-Date).AddMinutes(2)
    while ($process.MainWindowHandle -eq [IntPtr]::Zero -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
      Start-Sleep -Milliseconds 200
      $process.Refresh()
    }
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    [PolyvibeSpeech.Native]::MoveWindow($process.MainWindowHandle, $area.X, $area.Y, $area.Width, $area.Height, $true) | Out-Null
    foreach ($step in $Steps) {
      $deadline = (Get-Date).AddMinutes(6)
      while ($true) {
        $report = $null
        try { $report = Get-Content $env:POLYVIBE_SPEECH_REPORT -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $report = $null }
        if ($report -and $report.step -eq $step) { break }
        if ($process.HasExited -or (Get-Date) -gt $deadline -or ($report -and "$($report.step)" -like 'failed*')) {
          Save-Screen 'stuck'
          Get-Content (Join-Path $Output "app-$Name.err.log") -Tail 40
          throw "Dictation did not reach the step ${step}: $($report | ConvertTo-Json -Compress)"
        }
        Start-Sleep -Milliseconds 100
      }
      Save-Screen $step
      "OK: $step $($report | ConvertTo-Json -Compress)"
    }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
  foreach ($name in $variables.Keys) { Set-Item "Env:$name" $variables[$name] }
  Test-Run 'dictation' (Join-Path $fixtures 'french.wav') @('composer', 'offer', 'ready', 'recording', 'inserted', 'reading', 'silent', 'read-again', 'silent-again')
  Test-Run 'refused' 'denied' @('denied')
} finally {
  foreach ($name in @($variables.Keys) + 'POLYVIBE_SPEECH_RECORDING') { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
