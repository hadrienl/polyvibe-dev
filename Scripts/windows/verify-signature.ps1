# Fails unless each file has a valid Authenticode signature, by the publisher expected and with a
# timestamp, without which it would end with the certificate (#514).
#
# Usage: verify-signature.ps1 -Path <file>[, <file>…] [-Publisher <name>]
param(
  [Parameter(Mandatory)] [string[]] $Path,
  [string] $Publisher = 'SignPath Foundation'
)

$ErrorActionPreference = 'Stop'
# Not on the PATH of a runner: the Windows SDK's most recent.
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\10.*\x64\signtool.exe" |
  Sort-Object { [version]$_.Directory.Parent.Name } | Select-Object -Last 1
if (-not $signtool) { throw 'signtool.exe was not found: the Windows SDK is missing' }

foreach ($file in $Path) {
  $name = Split-Path -Leaf $file
  & $signtool.FullName verify /pa /all /v $file | Out-Host
  if ($LASTEXITCODE -ne 0) { throw "${name}: signtool refuses its signature" }
  $signature = Get-AuthenticodeSignature $file
  if ($signature.Status -ne 'Valid') { throw "${name}: $($signature.StatusMessage)" }
  $signer = $signature.SignerCertificate.GetNameInfo('SimpleName', $false)
  if ($signer -cne $Publisher) { throw "${name}: signed by '$signer', not by '$Publisher'" }
  if (-not $signature.TimeStamperCertificate) { throw "${name}: its signature has no timestamp" }
  Write-Host "OK: $name is signed by $signer"
}
