# The Windows installer as a person meets it (#513), silently, on the runner's own user and data folder:
#   1. a standard user, who is no administrator, installs it and uninstalls it;
#   2. the previous version is installed: files, menu, uninstall entry, nothing for the whole machine;
#   3. it opens from there on the sessions a Mac wrote, and is not replaced while its window is open;
#   4. the next version is installed over it while a program of the old one still runs (a copy on data
#      of its own stands for the terminal host): that program goes on, the data is the same. Files of
#      it are held, as an antivirus does: for good, nothing is changed; for a moment, it waits;
#   5. the next version opens on it, and knows its version;
#   6. uninstalled, the program is gone, its processes too, and the data stays.
#
# Usage: installer-windows.ps1 -Previous <setup.exe> -Next <setup.exe> -NextVersion <2.0.1> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Previous,
  [Parameter(Mandatory)] [string] $Next,
  [Parameter(Mandatory)] [string] $NextVersion,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
# Windows' own folders only on its PATH, as on a machine without Swift.
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"

$app = Join-Path $env:LOCALAPPDATA 'Programs\Polyvibe'
$executable = Join-Path $app 'Polyvibe.exe'
$data = Join-Path $env:LOCALAPPDATA 'com.hadrienl.VibeManager'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Polyvibe.lnk'
$uninstallKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{0E80CD9A-6703-46CE-83D5-B6986CCA3603}_is1'
if ((Test-Path $app) -or (Test-Path $data)) { throw "Polyvibe is already on this machine: $app, $data" }

# A failure does not stop the others from being looked for: they are counted at the end.
$script:failures = 0
function Assert([string] $Description, [scriptblock] $Condition) {
  if (& $Condition) { Write-Host "OK: $Description"; return }
  $script:failures += 1
  Write-Host "FAILED: $Description"
}

function Install([string] $Setup, [string] $Name) {
  $process = Start-Process -FilePath $Setup -PassThru -ArgumentList `
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/LANG=en', "/LOG=`"$Output\$Name.log`""
  $process.WaitForExit(300000) | Out-Null
  if (-not $process.HasExited) { throw "The installer still runs after five minutes ($Name)" }
  $process.ExitCode
}

function Open([string] $Name, [string] $DataDirectory) {
  $report = Join-Path $Output "report-$Name.json"
  Remove-Item -Force $report -ErrorAction SilentlyContinue
  $env:POLYVIBE_SHELL_REPORT = $report
  if ($DataDirectory) { $env:VIBE_DATA_DIRECTORY = $DataDirectory }
  # As the Start menu opens it: nothing redirected, so no standard output nor error at all.
  $process = Start-Process -FilePath $executable -PassThru
  # Kept open, or its exit code could not be read once it has ended.
  $null = $process.Handle
  Remove-Item Env:POLYVIBE_SHELL_REPORT, Env:VIBE_DATA_DIRECTORY -ErrorAction SilentlyContinue
  $deadline = (Get-Date).AddMinutes(3)
  while (-not $process.HasExited -and (Get-Date) -lt $deadline) {
    try { $content = Get-Content -Raw $report -ErrorAction Stop | ConvertFrom-Json } catch { $content = $null }
    $process.Refresh()
    if ($content -and $content.loaded -and $process.MainWindowHandle -ne [IntPtr]::Zero) { return $process }
    Start-Sleep -Milliseconds 200
  }
  Save-Screen "$Name-not-loaded"
  Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Application Error' } -MaxEvents 1 `
    -ErrorAction SilentlyContinue | ForEach-Object { Write-Host $_.Message }
  $state = if ($process.HasExited) { 'ended, exit code 0x{0:X8}' -f $process.ExitCode } else { 'still running' }
  if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  throw "No window with its sessions loaded ($Name): $state"
}

function Close($Process) {
  $Process.CloseMainWindow() | Out-Null
  if (-not $Process.WaitForExit(30000)) { throw 'Still running 30 s after its window was closed' }
}

function Save-Screen([string] $Name) {
  Add-Type -AssemblyName System.Windows.Forms, System.Drawing
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}

function Get-Sessions {
  (Get-Content -Raw (Join-Path $data 'sessions.json') | ConvertFrom-Json -Depth 100) | ConvertTo-Json -Depth 100 -Compress
}

# 1. A password of the moment, never shown; the account goes at the end.
$standard = 'polyvibe-user'
$password = "Aa1!$([guid]::NewGuid().ToString('N'))"
$secret = ConvertTo-SecureString $password -AsPlainText -Force
New-LocalUser -Name $standard -Password $secret | Out-Null
Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $standard
$shared = Join-Path $env:PUBLIC 'polyvibe-setup'
New-Item -ItemType Directory -Force $shared | Out-Null
icacls $shared /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null
# Start-Process hands them this account's environment: a TEMP they cannot write in, and the profile
# Windows finds their own folders by.
$ours = $env:TEMP, $env:TMP, $env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA
$env:TEMP = $env:TMP = $shared
$env:USERPROFILE = "$env:SystemDrive\Users\$standard"
$env:APPDATA = "$env:USERPROFILE\AppData\Roaming"
$env:LOCALAPPDATA = "$env:USERPROFILE\AppData\Local"
try {
  Copy-Item $Previous (Join-Path $shared 'setup.exe')
  $credential = New-Object System.Management.Automation.PSCredential $standard, $secret
  $run = Start-Process -FilePath (Join-Path $shared 'setup.exe') -Credential $credential -LoadUserProfile -PassThru `
    -WorkingDirectory $shared -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=$shared\standard.log"
  $null = $run.Handle
  $run.WaitForExit(300000) | Out-Null
  Copy-Item "$shared\standard.log" $Output -ErrorAction SilentlyContinue
  $theirs = "$env:SystemDrive\Users\$standard\AppData\Local\Programs\Polyvibe"
  Assert "a user who is no administrator installs it (exit code $($run.ExitCode))" {
    $run.ExitCode -eq 0 -and (Test-Path "$theirs\Polyvibe.exe") }
  if (Test-Path "$theirs\unins000.exe") {
    $run = Start-Process -FilePath "$theirs\unins000.exe" -Credential $credential -LoadUserProfile -PassThru `
      -WorkingDirectory $shared -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
    $null = $run.Handle
    $run.WaitForExit(120000) | Out-Null
    # The uninstaller goes on from a copy of itself.
    for ($i = 0; $i -lt 60 -and (Test-Path "$theirs\Polyvibe.exe"); $i++) { Start-Sleep -Milliseconds 500 }
    Assert 'and uninstalls it' { -not (Test-Path "$theirs\Polyvibe.exe") }
  }
} finally {
  $env:TEMP, $env:TMP, $env:USERPROFILE, $env:APPDATA, $env:LOCALAPPDATA = $ours
  Remove-LocalUser -Name $standard
  Remove-Item -Recurse -Force $shared -ErrorAction SilentlyContinue
}

# 2.
$code = Install $Previous 'install'
Assert "the installer ends well (exit code $code)" { $code -eq 0 }
Assert 'the program is in the user''s folder' { Test-Path $executable }
Assert 'it is in the Start menu' { Test-Path $shortcut }
Assert 'it is among the user''s programs, and not the machine''s' {
  (Test-Path "HKCU:\$uninstallKey") -and -not (Test-Path "HKLM:\$uninstallKey") }
$information = (Get-Item $executable).VersionInfo
Assert "Windows reads its name and version ($($information.FileDescription) $($information.ProductVersion))" {
  $information.FileDescription -eq 'Polyvibe' -and $information.ProductVersion }

# 3.
New-Item -ItemType Directory -Force $data | Out-Null
Copy-Item (Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json') (Join-Path $data 'sessions.json')
$window = Open 'previous'
Save-Screen 'previous'
Assert 'it opens from the folder it was installed in' { $window.MainModule.FileName -eq $executable }
. (Join-Path $PSScriptRoot 'stack-windows.ps1')
Assert-Stack $window 'the program installed'
Add-Type -Namespace Polyvibe -Name Window -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr SendMessageW(IntPtr window, uint message, IntPtr kind, IntPtr dpi);'
Assert 'its window has its icon, small and large' {
  # WM_GETICON
  @(0, 1 | Where-Object { [Polyvibe.Window]::SendMessageW($window.MainWindowHandle, 0x7F, [IntPtr]$_, [IntPtr]::Zero) -ne [IntPtr]::Zero }).Count -eq 2 }
$code = Install $Next 'refused'
Assert "it is not replaced while its window is open (exit code $code)" {
  $code -ne 0 -and -not $window.HasExited -and
    (Get-Item $executable).VersionInfo.ProductVersion -eq $information.ProductVersion }
Close $window
$sessions = Get-Sessions

# 4.
$isolated = Join-Path $env:RUNNER_TEMP 'polyvibe-installer-other'
New-Item -ItemType Directory -Force $isolated | Out-Null
$other = Open 'other' $isolated
# Reads a file without letting it be renamed: until the log of `$Name` says so, then two seconds more, or
# with `-ForGood` until it is stopped.
function Hold([string] $File, [string] $Name, [switch] $ForGood) {
  $job = Start-Job -ArgumentList $File, (Join-Path $Output "$Name.log"), $ForGood.IsPresent -ScriptBlock {
    param($File, $Log, $ForGood)
    $held = [System.IO.File]::Open($File, 'Open', 'Read', 'Read')
    try {
      'held'
      $deadline = (Get-Date).AddMinutes(3)
      while ((Get-Date) -lt $deadline) {
        # The installer makes its log after the file is held.
        if (-not $ForGood -and (Test-Path $Log) -and
          (Select-String -Path $Log -SimpleMatch "Held: $File" -Quiet)) { break }
        Start-Sleep -Milliseconds 100
      }
      Start-Sleep -Seconds 2
    } finally { $held.Dispose() }
  }
  $deadline = (Get-Date).AddSeconds(60)
  while (-not (Receive-Job $job -Keep)) {
    if ((Get-Date) -gt $deadline) { throw "$File could not be held ($Name)" }
    Start-Sleep -Milliseconds 200
  }
  $job
}
$before = Get-FileHash $executable
$holder = Hold $executable 'held' -ForGood
$code = Install $Next 'held'
Stop-Job $holder
Remove-Job $holder -Force
Assert "an executable held for good stops it before it changes anything (exit code $code)" {
  $code -eq 7 -and (Get-FileHash $executable).Hash -eq $before.Hash -and -not $other.HasExited -and
    -not (Get-ChildItem $app -Recurse -Filter '*.replaced') }
Assert 'its log says which file, and Windows'' error' {
  # ERROR_SHARING_VIOLATION
  Select-String -Path (Join-Path $Output 'held.log') -Pattern 'Given up after \d+ ms: .*\\Polyvibe\.exe \(32, ' -Quiet }
Assert 'and what to do' {
  $log = Join-Path $Output 'held.log'
  (Select-String -Path $log -SimpleMatch 'Polyvibe.exe is in use by another program' -Quiet) -and
    (Select-String -Path $log -SimpleMatch 'run this installer again' -Quiet) }
# The executable is asked for before the first file is written; the image only as it is replaced.
$image = Join-Path $app 'Polyvibe.png'
$holders = @((Hold $executable 'upgrade'), (Hold $image 'upgrade'))
$code = Install $Next 'upgrade'
Stop-Job -Job $holders
Remove-Job -Job $holders -Force
Assert 'it waits for an executable held for a moment' {
  Select-String -Path (Join-Path $Output 'upgrade.log') -Pattern 'Let go after \d+ ms: .*\\Polyvibe\.exe$' -Quiet }
Assert 'and for a file held as it is replaced' {
  Select-String -Path (Join-Path $Output 'upgrade.log') -Pattern 'Let go after \d+ ms: .*\\Polyvibe\.png$' -Quiet }
Assert "the next version is installed over it while one of its programs runs (exit code $code)" {
  $code -eq 0 -and (Get-Item $executable).VersionInfo.ProductVersion -eq $NextVersion }
Assert 'that program goes on, under another name' {
  -not $other.HasExited -and (Get-ChildItem $app -Filter 'Polyvibe.exe.*.replaced') }
Assert 'the sessions are the same' { (Get-Sessions) -eq $sessions }
Close $other

# 5.
$window = Open 'next'
Save-Screen 'next'
Assert 'the next version opens on them' {
  (Get-Content -Raw (Join-Path $Output 'report-next.json')) -match 'Persistance hors Mac' }
Close $window
$logs = Get-ChildItem $env:LOCALAPPDATA -Recurse -Filter 'app*.jsonl' -ErrorAction SilentlyContinue |
  Where-Object FullName -match 'VibeManager'
Assert "the application knows its version ($(@($logs).Count) logs)" {
  $logs | Get-Content | Select-String -SimpleMatch "`"$NextVersion`"" }

$notificationsKey = 'HKCU:\Software\Classes\AppUserModelId\com.hadrienl.VibeManager'
Assert 'its notifications have its name' { Test-Path $notificationsKey }

# 6. A copy still runs, as an agent's host would.
$other = Open 'left' $isolated
$sessions = Get-Sessions
$uninstaller = Start-Process -FilePath (Join-Path $app 'unins000.exe') -PassThru -Wait -ArgumentList `
  '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', "/LOG=`"$Output\uninstall.log`""
Assert "the uninstaller ends well (exit code $($uninstaller.ExitCode))" { $uninstaller.ExitCode -eq 0 }
for ($i = 0; $i -lt 60 -and (Test-Path $app); $i++) { Start-Sleep -Milliseconds 500 }
Assert 'the program is gone, the renamed files too' { -not (Test-Path $app) }
Assert 'what still ran is stopped' { $other.HasExited }
Assert 'it is no longer in the menu nor among the programs' {
  -not (Test-Path $shortcut) -and -not (Test-Path "HKCU:\$uninstallKey") }
Assert 'nor in the names of the notifications' { -not (Test-Path $notificationsKey) }
Assert 'the data stays' { (Get-Sessions) -eq $sessions }

if ($script:failures) { throw "$script:failures checks failed" }
