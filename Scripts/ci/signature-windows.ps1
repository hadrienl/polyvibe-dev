# Proves verify-signature.ps1 and check-metadata.ps1 (#514) before any real signature exists: an
# unsigned file, one signed without a timestamp, one by another publisher and one changed after its
# signature are refused, and one well signed is accepted. The certificate is made here, trusted by
# this machine for the time of the test, and never leaves it.
#
# Usage: signature-windows.ps1 -Program <an unsigned executable or DLL> -Installer <setup.exe> -Version <2.0.0>
param(
  [Parameter(Mandatory)] [string] $Program,
  [Parameter(Mandatory)] [string] $Installer,
  [Parameter(Mandatory)] [string] $Version
)

$ErrorActionPreference = 'Stop'
$verify = Join-Path $PSScriptRoot '..\windows\verify-signature.ps1'
$metadata = Join-Path $PSScriptRoot '..\windows\check-metadata.ps1'
$publisher = 'Polyvibe signature test'
$work = Join-Path ([IO.Path]::GetTempPath()) 'polyvibe-signature'
New-Item -ItemType Directory -Force $work | Out-Null

function Assert-Refused([string] $Description, [string] $Reason, [scriptblock] $Check) {
  try { & $Check } catch {
    if ("$_" -notlike "*$Reason*") { throw "${Description}: refused for another reason: $_" }
    Write-Host "OK: refused, $Description ($_)"
    return
  }
  throw "Accepted: $Description"
}
function New-Copy([string] $Name) {
  $copy = Join-Path $work $Name
  Copy-Item -Force $Program $copy
  $copy
}

Assert-Refused 'another version' 'ProductVersion' { & $metadata -Path $Installer -Version '0.0.1' }
Assert-Refused 'another product' 'ProductName' { & $metadata -Path "$env:SystemRoot\System32\cmd.exe" -Version $Version }

$certificate = New-SelfSignedCertificate -Type CodeSigningCert -Subject "CN=$publisher" `
  -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddDays(1)
# Read again: PowerShell 7 may get it from Windows PowerShell as a copy without its private key.
$certificate = Get-Item "Cert:\CurrentUser\My\$($certificate.Thumbprint)"
$root = New-Object System.Security.Cryptography.X509Certificates.X509Store 'Root', 'LocalMachine'
$root.Open('ReadWrite')
try {
  # The public half alone.
  $public = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($certificate.RawData)
  $root.Add($public)

  $unsigned = New-Copy 'unsigned.dll'
  Assert-Refused 'an unsigned file' 'signtool' { & $verify -Path $unsigned -Publisher $publisher }

  $bare = New-Copy 'no-timestamp.dll'
  Set-AuthenticodeSignature $bare -Certificate $certificate -HashAlgorithm SHA256 | Out-Null
  Assert-Refused 'a signature without a timestamp' 'timestamp' { & $verify -Path $bare -Publisher $publisher }

  # Free public services; one of them may be away.
  $signed = New-Copy 'signed.dll'
  foreach ($server in 'http://timestamp.digicert.com', 'http://timestamp.sectigo.com', 'http://timestamp.globalsign.com/tsa/r6advanced1') {
    try { Set-AuthenticodeSignature $signed -Certificate $certificate -HashAlgorithm SHA256 -TimestampServer $server | Out-Null }
    catch { Write-Host "${server}: $_" }
    if ((Get-AuthenticodeSignature $signed).TimeStamperCertificate) { break }
  }
  & $verify -Path $signed -Publisher $publisher
  Assert-Refused 'another publisher' 'not by' { & $verify -Path $signed }

  $changed = Join-Path $work 'changed.dll'
  $bytes = [IO.File]::ReadAllBytes($signed)
  # In the code, past the headers.
  $bytes[4096] = $bytes[4096] -bxor 0xFF
  [IO.File]::WriteAllBytes($changed, $bytes)
  Assert-Refused 'a file changed after its signature' 'signtool' { & $verify -Path $changed -Publisher $publisher }
} finally {
  $root.Remove($public)
  $root.Close()
  Remove-Item "Cert:\CurrentUser\My\$($certificate.Thumbprint)" -DeleteKey
  Remove-Item -Recurse -Force $work
}
# The last refusal left signtool's exit code.
$global:LASTEXITCODE = 0
