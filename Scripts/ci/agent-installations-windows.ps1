# Installs Codex and Claude Code on this Windows by each of their real installers, one at a time, and
# has Polyvibe look for them from the environment of an application started before (#880). No account:
# `--version` is all they are asked. Run after the tests were built, from Packages/VibeManagerKit.
#
# An installer that cannot be downloaded is a warning, not a failure: it is somebody else's server.
# An agent installed and not found is a failure.
param([string[]]$Only = @())

$ErrorActionPreference = 'Continue'
$PSNativeCommandUseErrorActionPreference = $false
$stale = $env:Path
$system = "$env:SystemRoot\System32;$env:SystemRoot"
$local = $env:LOCALAPPDATA
$results = [ordered]@{}

function Update-Path {
  $env:Path = @([Environment]::GetEnvironmentVariable('Path', 'Machine'),
    [Environment]::GetEnvironmentVariable('Path', 'User'), $stale) -join ';'
}

# Whether Polyvibe finds $Binary in $Fragment, started with the `Path` $Inherited.
function Test-Agent([string]$Name, [string]$Binary, [string]$Fragment, [string]$Inherited = $stale) {
  if ($Only.Count -and $Only -notcontains $Name) { return }
  $env:VIBE_AGENT_INSTALLATION = $Binary
  $env:VIBE_AGENT_INSTALLATION_PATH = $Fragment
  $env:VIBE_AGENT_INSTALLATION_STALE_PATH = $Inherited
  "::group::$Name"
  # The compiler's own folders are on the `Path` this script was started with.
  $env:Path = $stale
  swift test --skip-build --force-resolved-versions --build-system native --filter RealInstallationTests |
    Tee-Object -Variable output | Out-Host
  # A filter that matches no test succeeds too.
  $script:results[$Name] = if ($LASTEXITCODE -eq 0 -and $output -match "DETECTED $Binary") { 'found' } else { 'NOT FOUND' }
  '::endgroup::'
  Update-Path
}

# Runs an installer; $Proof is the file it must leave. Tried twice.
function Install-Agent([string]$Name, [string]$Proof, [scriptblock]$Installer) {
  if ($Only.Count -and -not ($Only | Where-Object { $_ -like "$Name*" })) { return $false }
  foreach ($attempt in 1..2) {
    & $Installer 2>&1 | Out-Host
    if (Get-Item $Proof -ErrorAction SilentlyContinue) { Update-Path; return $true }
  }
  Write-Host "::warning::$Name left nothing at ${Proof}: not tested."
  $script:results[$Name] = 'not installed'
  return $false
}

function Remove-Path([string]$Folder) {
  $kept = ([Environment]::GetEnvironmentVariable('Path', 'User') -split ';') | Where-Object { $_ -and $_ -ne $Folder }
  [Environment]::SetEnvironmentVariable('Path', ($kept -join ';'), 'User')
}

# Nothing of the runner's own, nor of the tests before.
if (Test-Path "$env:APPDATA\npm") { Rename-Item "$env:APPDATA\npm" 'npm-before' }

# npm, its folder in no `Path`: then with a `Path` that has no node either, which `codex.cmd` needs.
if (Install-Agent 'npm' "$env:APPDATA\npm\codex.cmd" {
    npm install -g --ignore-scripts --prefix "$env:APPDATA\npm" '@openai/codex' }) {
  Test-Agent 'npm' 'codex' '\npm\codex.cmd'
  Test-Agent 'npm, without node' 'codex' '\npm\codex.cmd' $system
  Remove-Item "$env:APPDATA\npm" -Recurse -Force
}

# The installers of OpenAI and Anthropic.
if (Install-Agent 'native Codex' "$local\Programs\OpenAI\Codex\bin\codex.exe" {
    powershell -NoProfile -ExecutionPolicy Bypass -Command 'irm https://chatgpt.com/codex/install.ps1 | iex' }) {
  Test-Agent 'native Codex' 'codex' '\Programs\OpenAI\Codex\bin\codex.exe'
  Remove-Path "$local\Programs\OpenAI\Codex\bin"
  # Junctions: removed themselves, not what they lead to.
  cmd /c rmdir "$local\Programs\OpenAI\Codex\bin"
  Remove-Item "$env:USERPROFILE\.codex\packages" -Recurse -Force
}
if (Install-Agent 'native Claude Code' "$env:USERPROFILE\.local\bin\claude.exe" {
    powershell -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex' }) {
  Test-Agent 'native Claude Code' 'claude' '\.local\bin\claude.exe'
  Remove-Item "$env:USERPROFILE\.local\bin\claude.exe" -Force
}

# WinGet, with its links, then as it leaves a user who may not make any: the package's folder on the
# `Path`, and Codex under the name of its archive's file.
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
  Install-PSResource Microsoft.WinGet.Client -TrustRepository
  Repair-WinGetPackageManager -Latest
}
$agreed = '--accept-source-agreements', '--accept-package-agreements', '--disable-interactivity'
$links = "$local\Microsoft\WinGet\Links"
$packages = "$local\Microsoft\WinGet\Packages"
if (Install-Agent 'WinGet Codex' "$packages\OpenAI.Codex_*\codex-*-pc-windows-msvc.exe" {
    winget install --id OpenAI.Codex -e -s winget @agreed }) {
  Test-Agent 'WinGet Codex' 'codex' '\WinGet\Links\codex.exe'
  Remove-Item "$links\codex.exe" -Force
  Test-Agent 'WinGet Codex, without a link' 'codex' '\WinGet\Packages\OpenAI.Codex_'
  winget uninstall --id OpenAI.Codex -e --disable-interactivity | Out-Host
  Remove-Item "$packages\OpenAI.Codex_*" -Recurse -Force -ErrorAction SilentlyContinue
}
if (Install-Agent 'WinGet Claude Code' "$packages\Anthropic.ClaudeCode_*\claude.exe" {
    winget install --id Anthropic.ClaudeCode -e -s winget @agreed }) {
  Test-Agent 'WinGet Claude Code' 'claude' '\WinGet\Links\claude.exe'
  Remove-Item "$links\claude.exe" -Force
  Test-Agent 'WinGet Claude Code, without a link' 'claude' '\WinGet\Packages\Anthropic.ClaudeCode_'
  winget uninstall --id Anthropic.ClaudeCode -e --disable-interactivity | Out-Host
}

# The desktop application of the Store. Started by its user, it copies the `codex.exe` of its package
# under `OpenAI\Codex\bin\<build>`; on the CI, with nobody signed in, it did not. Its own copy is waited
# for a little, then made here, from the same file, at the place the application uses.
$copies = "$local\OpenAI\Codex\bin"
if (Install-Agent 'desktop application' "$copies\*\codex.exe" {
    winget install --id 9PLM9XGG6VKS -s msstore @agreed
    $package = Get-AppxPackage -Name OpenAI.Codex
    if (-not $package) { return }
    $application = ([xml](Get-Content "$($package.InstallLocation)\AppxManifest.xml")).Package.Applications.Application
    Start-Process "shell:AppsFolder\$($package.PackageFamilyName)!$(@($application)[0].Id)"
    foreach ($second in 1..20) {
      if (Get-Item "$copies\*\codex.exe" -ErrorAction SilentlyContinue) { break }
      Start-Sleep 1
    }
    if (Get-Item "$copies\*\codex.exe" -ErrorAction SilentlyContinue) {
      'Copied by the application.'
      # It may still be writing it.
      Start-Sleep 5
    } else {
      'Not copied by the application: copied by this script.'
      New-Item -ItemType Directory -Force "$copies\0123456789abcdef" | Out-Null
      Copy-Item "$($package.InstallLocation)\app\resources\*.exe" "$copies\0123456789abcdef"
    }
  }) {
  Test-Agent 'desktop application' 'codex' '\OpenAI\Codex\bin\'
}

''
'Installations:'
$results.GetEnumerator() | ForEach-Object { '  {0}: {1}' -f $_.Key, $_.Value }
if ($results.Values -contains 'NOT FOUND') { exit 1 }
# What the last program returned is not this script's answer.
exit 0
