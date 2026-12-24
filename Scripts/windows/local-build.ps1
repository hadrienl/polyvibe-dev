# A Release build to try out before a pull request is merged, named after what it carries, as
# Scripts/local-build.sh does on the Mac (#516): "Polyvibe #159" in the window's title.
#
#   Scripts/windows/local-build.ps1                  # labelled after the branch's ticket (#159), or the commit
#   Scripts/windows/local-build.ps1 -Label '#159 b'  # labelled as given
#
# The package lands in Downloads\Polyvibe-local-<commit>. It looks for no update and installs nothing.
# Launch it as an isolated copy, as the last lines say: otherwise it opens the sessions of the Polyvibe
# in use.
param([string] $Label)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$commit = git -C $repository rev-parse --short HEAD
if ($LASTEXITCODE -ne 0) { throw 'Not a Git repository.' }
$branch = git -C $repository branch --show-current

# The ticket in the branch's name — feat/159-window-title, fix/106-… — or else the commit.
if (-not $Label) { $Label = if ($branch -match '/([0-9]+)(-|$)') { "#$($Matches[1])" } else { $commit } }

$output = Join-Path $HOME "Downloads\Polyvibe-local-$commit"
if (Test-Path $output) { Remove-Item -Recurse -Force $output }
$key = $env:POLYVIBE_UPDATE_PUBLIC_KEY
try {
  $env:POLYVIBE_UPDATE_PUBLIC_KEY = $null
  $env:POLYVIBE_DISPLAY_NAME = "Polyvibe $Label"
  & (Join-Path $PSScriptRoot 'build.ps1') -Output $output -Version '1.0.0-local'
} finally {
  $env:POLYVIBE_UPDATE_PUBLIC_KEY = $key
  $env:POLYVIBE_DISPLAY_NAME = $null
}
Write-Host "==> Polyvibe ${Label}:"
Write-Host "`$env:VIBE_DATA_DIRECTORY = `"$output-data`""
Write-Host "& `"$output\Polyvibe.exe`""
