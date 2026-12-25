# Makes what a person downloads from the folder package.ps1 gathered (#513): the installer
# (installer.iss, Inno Setup) and the portable archive.
#
# Usage: installer.ps1 -Package <folder> -Output <folder> [-Compression <lzma2/max>] [-InstallerOnly] [-Define <name=value>…]
param(
  [Parameter(Mandatory)] [string] $Package,
  [Parameter(Mandatory)] [string] $Output,
  # `none`, for a test that only needs an installer.
  [string] $Compression = 'lzma2/max',
  [switch] $InstallerOnly,
  # Other values for installer.iss, for a test of what it refuses (components-windows.ps1).
  [string[]] $Define = @()
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'tools.ps1')
New-Item -ItemType Directory -Force $Output | Out-Null
$Package = (Resolve-Path $Package).Path
$Output = (Resolve-Path $Output).Path
$tools = Join-Path ([IO.Path]::GetTempPath()) 'polyvibe-installer-tools'
New-Item -ItemType Directory -Force $tools | Out-Null

# Inno Setup 6.7.4, free for any use, in a folder of its own.
$compiler = Join-Path $tools 'inno-6.7.4\ISCC.exe'
if (-not (Test-Path $compiler)) {
  $setup = Join-Path $tools 'innosetup-6.7.4.exe'
  Get-PinnedFile -Path $setup `
    -Uri 'https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe' `
    -Hash 'A549929319F9120716677C685535CA4671E4B937B5FDC87E2585F32D8EB30E8C'
  $installed = Start-Process -FilePath $setup -PassThru -Wait -ArgumentList `
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/NOICONS', "/DIR=`"$(Split-Path $compiler)`""
  if ($installed.ExitCode -ne 0 -or -not (Test-Path $compiler)) { throw "Inno Setup did not install: $($installed.ExitCode)" }
}

# The version is the package's: one place says it.
$information = (Get-Item (Join-Path $Package 'Polyvibe.exe')).VersionInfo
if (-not $information.ProductVersion) { throw 'Polyvibe.exe has no version: package.ps1 writes it.' }
# What the version before reads in the installer it downloaded (#515): the whole build, which
# Windows' four numbers cannot hold, and the protocol of the terminal host.
$properties = Get-Content -Raw (Join-Path $Package 'Info.plist')
if ($properties -notmatch '<key>CFBundleVersion</key>\s*<string>([\d.]+)</string>') { throw 'Info.plist has no build: package.ps1 writes it.' }
$build = $Matches[1]
$wire = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Sources\VibeTerminal\TerminalHostWire.swift'
if ((Get-Content -Raw $wire) -notmatch '(?m)^ *static let protocolVersion = (\d+)\r?$') { throw "The terminal host's protocol version was not found" }
$hostProtocol = $Matches[1]
& $compiler /Qp "/DSource=$Package" "/DVersion=$($information.ProductVersion)" `
  "/DFileVersion=$($information.FileVersion)" "/DBuild=$build" "/DHostProtocol=$hostProtocol" `
  "/DCompression=$Compression" "/O$Output" @($Define | ForEach-Object { "/D$_" }) `
  (Join-Path $PSScriptRoot 'installer.iss')
if ($LASTEXITCODE -ne 0) { throw 'The installer did not compile.' }

if (-not $InstallerOnly) {
  $archive = Join-Path $Output 'Polyvibe-windows-x64.zip'
  Remove-Item -Force $archive -ErrorAction SilentlyContinue
  # One folder in the archive, whatever the package's is called.
  $portable = Join-Path $tools 'portable'
  Remove-Item -Recurse -Force $portable -ErrorAction SilentlyContinue
  New-Item -ItemType Directory $portable | Out-Null
  New-Item -ItemType Junction -Path (Join-Path $portable 'Polyvibe') -Target $Package | Out-Null
  Add-Type -AssemblyName System.IO.Compression.FileSystem
  [IO.Compression.ZipFile]::CreateFromDirectory($portable, $archive)
  # The link alone, never what it leads to.
  [IO.Directory]::Delete((Join-Path $portable 'Polyvibe'))
}
Get-ChildItem $Output -File | Select-Object Name, Length | Format-Table | Out-Host
