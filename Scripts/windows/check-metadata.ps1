# Fails unless each file says it is Polyvibe, at this version (#514): SignPath only signs files whose
# product name is the project's and whose product version is the same throughout a build.
#
# Usage: check-metadata.ps1 -Path <file>[, <file>…] -Version <2.0.0>
param(
  [Parameter(Mandatory)] [string[]] $Path,
  [Parameter(Mandatory)] [string] $Version
)

$ErrorActionPreference = 'Stop'
foreach ($file in $Path) {
  $name = Split-Path -Leaf $file
  $information = (Get-Item $file).VersionInfo
  foreach ($expected in @(@('ProductName', 'Polyvibe'), @('ProductVersion', $Version))) {
    # Inno Setup pads its installer's with spaces, to a fixed width.
    $found = ([string]$information.($expected[0])).TrimEnd()
    if ($found -cne $expected[1]) { throw "${name}: $($expected[0]) is '$found', not '$($expected[1])'" }
  }
  Write-Host "OK: $name is Polyvibe $Version"
}
