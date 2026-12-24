# Builds Polyvibe for Windows in release and gathers its package (package.ps1): what the release
# workflow and local-build.ps1 both run (#516). Needs Swift 6.4.2, Visual Studio's C++ tools, Python
# and PowerShell 7.
#
# Usage: build.ps1 -Output <folder> [-Version <2.0.0>] [-Build <1>]
#        tools.ps1 says what the environment may give.
param(
  [Parameter(Mandatory)] [string] $Output,
  [string] $Version,
  [string] $Build = '1'
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
Push-Location (Join-Path $PSScriptRoot '..\..')
try {
  swift package --package-path App/VibeManagerWindows resolve --force-resolved-versions
  if ($LASTEXITCODE -ne 0) { throw 'The packages did not resolve.' }
  # The mismatch of Clang and the STL is known (windows.yml, #484).
  $options = '--package-path', 'App/VibeManagerWindows', '-c', 'release', '--force-resolved-versions',
    '--build-system', 'native', '-Xcc', '-D_ALLOW_COMPILER_AND_STL_VERSION_MISMATCH'
  swift build @options --product Polyvibe
  if ($LASTEXITCODE -ne 0) { throw 'Polyvibe did not build.' }
  $binPath = swift build @options --show-bin-path
  if ($LASTEXITCODE -ne 0) { throw 'The build has no folder.' }
  python Scripts/compile-xcstrings.py Packages/VibeManagerKit/Sources "$binPath"
  if ($LASTEXITCODE -ne 0) { throw 'The catalogs did not compile.' }
  & (Join-Path $PSScriptRoot 'package.ps1') -BinPath $binPath -Output $Output -Version $Version -Build $Build
  $check = (Resolve-Path 'Scripts/ci/check-windows-libraries.py').Path
  Push-Location $Output
  try {
    python $check
    if ($LASTEXITCODE -ne 0) { throw 'A library is missing from the package.' }
  } finally {
    Pop-Location
  }
} finally {
  Pop-Location
}
