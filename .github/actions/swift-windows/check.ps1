# Whether `swift` answers, with the release asked for. Installed but missing from the path, it is put
# back there. Otherwise what is left of it is removed for a second installation, or, with -Last, the
# step fails.
param(
  [Parameter(Mandatory)] [string] $Swift,
  [switch] $Last
)
$ErrorActionPreference = 'Stop'

function Test-Swift {
  if (-not (Get-Command swift -ErrorAction SilentlyContinue)) { return $false }
  # The installer sets it: without the SDK, `swift` answers and builds nothing.
  if (-not $env:SDKROOT -or -not (Test-Path $env:SDKROOT)) { return $false }
  try { $said = & swift --version 2>&1 | Out-String } catch { return $false }
  Write-Host $said
  return $LASTEXITCODE -eq 0 -and $said -match "Swift version $([regex]::Escape($Swift))(?![.\d])"
}

function Write-Answer([string] $answer) {
  "answers=$answer" | Out-File -FilePath $env:GITHUB_OUTPUT -Encoding utf8 -Append
}

if (Test-Swift) { Write-Answer 'true'; exit 0 }

$roots = @("$env:USERPROFILE\AppData\Local\Programs\Swift", "$env:ProgramFiles\Swift")
$folders = @(
  foreach ($root in $roots) {
    foreach ($place in "Toolchains\$Swift*\usr\bin", "Runtimes\$Swift*\usr\bin", "Tools\$Swift*") {
      Get-Item -Path (Join-Path $root $place) -ErrorAction SilentlyContinue |
        ForEach-Object { $_.FullName }
    }
  }
)

# For who reads the log: what the installer left, on the disk and in the registry.
Write-Host "Swift's folders: $($folders -join '; ')"
foreach ($level in 'Machine', 'User') {
  $entries = [Environment]::GetEnvironmentVariable('Path', $level) -split ';' -match 'Swift'
  Write-Host "Swift in the $level path: $($entries -join '; ')"
}

if ($folders) {
  $env:Path = "$($folders -join ';');$env:Path"
  if (Test-Swift) {
    # Each line goes before the one above it.
    [Array]::Reverse($folders)
    $folders | Out-File -FilePath $env:GITHUB_PATH -Encoding utf8 -Append
    Write-Host '::warning::Swift was installed but missing from the path: put back.'
    Write-Answer 'true'
    exit 0
  }
}

$log = Join-Path $env:RUNNER_TEMP 'install.log'
if (Test-Path $log) { Get-Content $log -Tail 40 | Write-Host }

if ($Last) {
  Write-Host "::error::Swift $Swift does not answer after two installations."
  exit 1
}

Write-Host "::warning::Swift $Swift does not answer: installed a second time."
# The installer does nothing for a release it believes installed.
$installer = Join-Path ([IO.Path]::GetTempPath()) 'installer.exe'
if (Test-Path $installer) {
  try {
    $process = Start-Process -FilePath $installer -ArgumentList '/uninstall', '/quiet' -PassThru
    if ($process.WaitForExit(300000)) {
      Write-Host "Uninstalled, exit code $($process.ExitCode)"
    } else {
      Write-Host 'Still uninstalling after five minutes: stopped.'
      $process.Kill($true)
    }
  } catch {
    Write-Host "Not uninstalled: $($_.Exception.Message)"
  }
}
Write-Answer 'false'
exit 0
