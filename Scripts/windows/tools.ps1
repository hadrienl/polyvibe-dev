# What the Windows packaging scripts share (#513): downloads pinned by their hash, and the version
# written in a package. Dot-sourced by package.ps1 and installer.ps1.

# Downloads a file and keeps it only if it is the one expected.
function Get-PinnedFile {
  param(
    [Parameter(Mandatory)] [string] $Uri,
    [Parameter(Mandatory)] [string] $Hash,
    [Parameter(Mandatory)] [string] $Path
  )
  # Without its progress bar, which slows Windows PowerShell's download many times over.
  $ProgressPreference = 'SilentlyContinue'
  Invoke-WebRequest -UseBasicParsing -Uri $Uri -OutFile $Path -MaximumRetryCount 3 -RetryIntervalSec 5
  $found = (Get-FileHash -Algorithm SHA256 $Path).Hash
  if ($found -ne $Hash) {
    Remove-Item -Force $Path
    throw "Unexpected file from ${Uri}: $found"
  }
}

# The version of the Mac's build settings, the application's one version (Configuration/Shared.xcconfig).
function Get-PolyvibeVersion {
  $settings = Join-Path $PSScriptRoot '..\..\Configuration\Shared.xcconfig'
  $line = Select-String -Path $settings -Pattern '^MARKETING_VERSION\s*=\s*(\S+)' | Select-Object -First 1
  if (-not $line) { throw "No MARKETING_VERSION in $settings" }
  $line.Matches[0].Groups[1].Value
}

# `2.0.0-rc.1` and 7 give 2.0.0.7: Windows' own four numbers. The build of a final version, 140.1
# (ADR 0033), gives its first one, for want of room.
function Get-FileVersion([string] $Version, [string] $Build) {
  if ($Build -notmatch '^\d+(\.\d+)*$') { throw "Not a build: $Build" }
  if ($Version -notmatch '^(\d+)\.(\d+)\.(\d+)(-[0-9A-Za-z.-]+)?$') { throw "Not a version: $Version" }
  "$($Matches[1]).$($Matches[2]).$($Matches[3]).$($Build.Split('.')[0])"
}

# Gives the package its version: in Polyvibe.exe, with its icon, for Windows (Explorer, Task Manager);
# in Info.plist beside it, which Foundation reads as it does on the Mac (`ApplicationFacts`). With them,
# what its updates need (#515, `UpdatePackage`), from the environment:
#   POLYVIBE_UPDATE_PUBLIC_KEY     the public half of the key that signs them, in base 64
#                                  (Scripts/sign-desktop-update.py); none, and it looks for none.
#   POLYVIBE_UPDATE_FEED, POLYVIBE_UPDATE_UNSTABLE_FEED    other feeds than polyvibe.dev's, for a test.
#   POLYVIBE_DISPLAY_NAME          the window's title, for a local build (local-build.ps1).
function Set-PolyvibeVersion {
  param(
    [Parameter(Mandatory)] [string] $Package,
    [Parameter(Mandatory)] [string] $Version,
    [Parameter(Mandatory)] [string] $Build
  )
  $number = Get-FileVersion $Version $Build
  # rcedit 2.0.0 (MIT), Electron's own tool: it stays on the machine that packages.
  $rcedit = Join-Path ([IO.Path]::GetTempPath()) 'rcedit-2.0.0.exe'
  Get-PinnedFile -Path $rcedit `
    -Uri 'https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe' `
    -Hash '3E7801DB1A5EDBEC91B49A24A094AAD776CB4515488EA5A4CA2289C400EADE2A'
  & $rcedit (Join-Path $Package 'Polyvibe.exe') `
    --set-icon (Join-Path $PSScriptRoot '..\..\App\VibeManagerWindows\Polyvibe.ico') `
    --set-file-version $number --set-product-version $number `
    --set-version-string ProductVersion $Version `
    --set-version-string ProductName Polyvibe `
    --set-version-string FileDescription Polyvibe `
    --set-version-string CompanyName 'Hadrien Lanneau' `
    --set-version-string LegalCopyright 'Copyright (c) 2026 Hadrien Lanneau. MIT License.' `
    --set-version-string OriginalFilename Polyvibe.exe
  if ($LASTEXITCODE -ne 0) { throw 'The icon and the version were not written.' }
  $updates = ''
  if ($env:POLYVIBE_UPDATE_PUBLIC_KEY) {
    $key = $env:POLYVIBE_UPDATE_PUBLIC_KEY.Trim()
    if ([Convert]::FromBase64String($key).Length -ne 32) { throw 'POLYVIBE_UPDATE_PUBLIC_KEY is not a key.' }
    $feed = if ($env:POLYVIBE_UPDATE_FEED) { $env:POLYVIBE_UPDATE_FEED } else { 'https://polyvibe.dev/appcast-windows.xml' }
    $unstable = if ($env:POLYVIBE_UPDATE_UNSTABLE_FEED) { $env:POLYVIBE_UPDATE_UNSTABLE_FEED }
      elseif ($env:POLYVIBE_UPDATE_FEED) { $feed }
      else { 'https://polyvibe.dev/appcast-windows-unstable.xml' }
    $updates = @"

  <key>SUPublicEDKey</key>
  <string>$key</string>
  <key>SUFeedURL</key>
  <string>$feed</string>
  <key>PolyvibeUnstableFeedURL</key>
  <string>$unstable</string>
"@
  }
  $name = ''
  if ($env:POLYVIBE_DISPLAY_NAME) {
    $name = @"

  <key>CFBundleDisplayName</key>
  <string>$([Security.SecurityElement]::Escape($env:POLYVIBE_DISPLAY_NAME))</string>
"@
  }
  # No identifier: Foundation names the user's defaults after one, and theirs would be lost.
  @"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleShortVersionString</key>
  <string>$Version</string>
  <key>CFBundleVersion</key>
  <string>$Build</string>$name$updates
</dict>
</plist>
"@ | Set-Content -Encoding utf8NoBOM (Join-Path $Package 'Info.plist')
}
