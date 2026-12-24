# Gathers what Polyvibe needs to run on a Windows machine without Swift: the executable, with its icon
# and its version, and its resource folders, the Swift runtime's DLLs, the Visual C++ runtime's DLLs
# (app-local, as Microsoft allows), and the installer of the Windows App Runtime 1.5 that WinUI 3
# needs, which the executable runs by itself, quietly, where that runtime is missing; the text of
# the application in every language; WinSparkle, which finds its updates; the licences of what it
# carries; and the README.txt and LISEZMOI.txt of the portable archive. `installer.ps1` makes the installer and the
# archive from this folder.
#
# Usage: package.ps1 -BinPath <swift build --show-bin-path> -Output <folder> [-Version <2.0.0>] [-Build <1>]
# A release gives POLYVIBE_UPDATE_PUBLIC_KEY in the environment (tools.ps1): without it the
# application looks for no update, and says so in its settings.
param(
  [Parameter(Mandatory)] [string] $BinPath,
  [Parameter(Mandatory)] [string] $Output,
  [string] $Version,
  [string] $Build = '1'
)

$ErrorActionPreference = 'Stop'
$repository = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
. (Join-Path $PSScriptRoot 'tools.ps1')
# The Mac's version, unless the release gives its own.
if (-not $Version) { $Version = Get-PolyvibeVersion }
New-Item -ItemType Directory -Force $Output | Out-Null

Copy-Item (Join-Path $BinPath 'Polyvibe.exe') $Output
Copy-Item (Join-Path $repository 'App\VibeManagerWindows\LISEZMOI.txt') $Output
Copy-Item (Join-Path $repository 'App\VibeManagerWindows\README.txt') $Output
# Shown by Windows above the notifications (#508).
Copy-Item (Join-Path $repository 'site\assets\icon-256.png') (Join-Path $Output 'Polyvibe.png')
Get-ChildItem $BinPath -Filter '*.dll' | Copy-Item -Destination $Output
# The portable catalog loader reads these beside the executable (#499).
Get-ChildItem $BinPath -Filter 'Vibe*.json' | Copy-Item -Destination $Output
Get-ChildItem $BinPath -Directory -Filter '*.resources' | Copy-Item -Destination $Output -Recurse

# The text in every language, read next to the executable (#483). The compiler writes only inside
# the folder it runs in: the repository, then the files are copied.
Push-Location $repository
try {
  python Scripts/compile-xcstrings.py Packages/VibeManagerKit/Sources catalogs
  if ($LASTEXITCODE -ne 0) { throw "The catalogs did not compile." }
  Get-ChildItem catalogs -Filter '*.json' | Copy-Item -Destination $Output
} finally {
  Pop-Location
}

# The licences: Polyvibe's own, and those of everything it carries, whisper.cpp's included (#511).
Copy-Item (Join-Path $repository 'LICENSE') (Join-Path $Output 'LICENSE.txt')
Push-Location $Output
try {
  python (Join-Path $repository 'Scripts\third-party-notices.py') windows
  if ($LASTEXITCODE -ne 0) { throw 'The licences were not gathered.' }
} finally {
  Pop-Location
}

Set-PolyvibeVersion -Package $Output -Version $Version -Build $Build

# The Swift runtime: the folder of swiftCore.dll on the PATH the toolchain set.
$runtime = Split-Path (Get-Command swiftCore.dll).Source
Write-Host "Swift runtime: $runtime"
Get-ChildItem $runtime -Filter '*.dll' | Copy-Item -Destination $Output

# The Visual C++ runtime, from Visual Studio's redistributable folder.
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath
$crt = Get-ChildItem "$vs\VC\Redist\MSVC\*\x64\Microsoft.VC*.CRT" -Directory | Sort-Object FullName | Select-Object -Last 1
Write-Host "Visual C++ runtime: $($crt.FullName)"
Get-ChildItem $crt.FullName -Filter '*.dll' | Copy-Item -Destination $Output

# The Windows App Runtime 1.5, the version the WinUI bindings were generated against, checked
# against the hash of the file Microsoft published.
Get-PinnedFile -Path (Join-Path $Output 'WindowsAppRuntimeInstaller.exe') `
  -Uri 'https://download.microsoft.com/download/4f5a8b87-f017-485d-8cf7-c16e82671dbe/WindowsAppRuntimeInstall-x64.exe' `
  -Hash '7418DC8DC18CFEE1CDC1B087A326EA6FD66E2E3A5E1C76D49FA948737A83A45E'

# WinSparkle 0.9.4 (MIT), the publisher's own build, which finds, downloads and checks the updates (#515).
$winSparkle = Join-Path ([IO.Path]::GetTempPath()) 'polyvibe-winsparkle-0.9.4'
Get-PinnedFile -Path "$winSparkle.zip" `
  -Uri 'https://github.com/vslavik/winsparkle/releases/download/v0.9.4/WinSparkle-0.9.4.zip' `
  -Hash '6037DF37FC263BD1650A1C4949681A9D40FFE991D01F35892A406CB5D103C976'
Expand-Archive -Force "$winSparkle.zip" $winSparkle
Copy-Item (Join-Path $winSparkle 'WinSparkle-0.9.4\x64\Release\WinSparkle.dll') $Output

Get-ChildItem $Output | Select-Object Name, Length | Format-Table | Out-Host
