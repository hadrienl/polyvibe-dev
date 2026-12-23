# The page of the avatars in the real settings window (#510): the archive of an avatar made on a Mac
# is imported, kept, put in use, then exported and read again from outside. The state is read from
# `AvatarsProof`'s report, which also answers in the place of the system's file dialogs.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, System.IO.Compression.FileSystem
Add-Type -Namespace PolyvibeAvatars -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfoW(uint action, uint parameter, ref int value, uint flags);
[System.Runtime.InteropServices.DllImport("user32.dll", SetLastError = true)]
public static extern bool SystemParametersInfoW(uint action, uint parameter, System.IntPtr value, uint flags);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$archive = (Resolve-Path (Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Sources\VibeAvatar\Resources\DefaultAvatar.zip')).Path
$data = Join-Path $env:RUNNER_TEMP ("avatars-" + [guid]::NewGuid())
New-Item -ItemType Directory $data | Out-Null
$reportPath = Join-Path $Output 'report.json'
$exported = Join-Path $Output 'exported.zip'
Remove-Item $reportPath, "$reportPath.command", $exported -ErrorAction SilentlyContinue
$process = $null
# Windows Server has its animations off: the preview would keep still. SPI_GETCLIENTAREAANIMATION
# 0x1042, SPI_SETCLIENTAREAANIMATION 0x1043; put back at the end.
$animated = 0
[PolyvibeAvatars.Native]::SystemParametersInfoW(0x1042, 0, [ref] $animated, 0) | Out-Null
[PolyvibeAvatars.Native]::SystemParametersInfoW(0x1043, 0, [IntPtr] 1, 0) | Out-Null

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "avatars-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Stop-Proof([string] $What) {
  Save-Screen 'failed'
  Get-Content $reportPath -Raw -ErrorAction SilentlyContinue
  Get-Content (Join-Path $Output 'app.err.log') -Tail 40 -ErrorAction SilentlyContinue
  throw "FAILED: $What"
}
# Waits for the report to meet `$Condition`, sixty seconds at most.
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 60) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { Stop-Proof "the application ended, exit code $($process.ExitCode) ($What)" }
    try {
      $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if (& $Condition $r) { Write-Host "OK: $What"; return }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 100
  }
  Stop-Proof $What
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}

try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  # The settings open by themselves with their report.
  $env:POLYVIBE_SETTINGS_REPORT = Join-Path $Output 'settings.json'
  $env:POLYVIBE_AVATARS_REPORT = $reportPath
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  Expect 'the default avatar is read' {
    param($r) @($r.rows).Count -eq 1 -and $r.inUse -eq 'default' } 240
  Ask 'open avatars'
  Expect 'the page shows it, its ten expressions with it' {
    param($r) $r.page -eq 'avatars' -and $r.pictures -eq 1 -and $r.tiles -eq 10 }
  Expect 'its preview moves' {
    param($r) @($r.expressions).Count -ge 3 -and @($r.expressions -like 'mouth*').Count -gt 0 }
  Start-Sleep -Seconds 1
  Save-Screen 'default'
  Ask "import $archive"
  Expect 'the archive of a Mac is imported, to check' {
    param($r) @($r.rows).Count -eq 2 -and $r.isDraft -and $r.tiles -eq 10 -and @($r.notes).Count -eq 0 }
  Start-Sleep -Seconds 1
  Save-Screen 'draft'
  Ask 'keep selected'
  Expect 'kept, it is the avatar of the panel' {
    param($r) -not $r.isDraft -and $r.inUse -ne 'default' }
  Ask "export $exported"
  for ($i = 0; $i -lt 100 -and -not (Test-Path $exported); $i++) { Start-Sleep -Milliseconds 100 }
  if (-not (Test-Path $exported)) { Stop-Proof 'the archive is exported' }
  $zip = [System.IO.Compression.ZipFile]::OpenRead($exported)
  try {
    $names = @($zip.Entries | ForEach-Object FullName)
    # Read, not only listed: each picture starts as a PNG does.
    $images = @($zip.Entries | Where-Object { $_.FullName -like '*.png' } | Where-Object {
      $stream = $_.Open()
      try { ($stream.ReadByte(), $stream.ReadByte(), $stream.ReadByte(), $stream.ReadByte()) -join ',' -eq '137,80,78,71' }
      finally { $stream.Dispose() }
    })
  } finally { $zip.Dispose() }
  if ($images.Count -lt 10) { Stop-Proof "the archive exported is whole: $($names -join ', ')" }
  "OK: exported, $($names -join ', ')"
  Start-Sleep -Seconds 1
  Save-Screen 'kept'
} finally {
  [PolyvibeAvatars.Native]::SystemParametersInfoW(0x1043, 0, [IntPtr] $animated, 0) | Out-Null
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_SETTINGS_REPORT, Env:POLYVIBE_AVATARS_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
