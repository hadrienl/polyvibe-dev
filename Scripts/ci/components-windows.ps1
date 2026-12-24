# The two components of Microsoft's the installer downloads when they are missing (#514), on a machine
# that is first left without them, with a small program in Polyvibe's place:
#   1. another file at the Windows App Runtime's address, no file at all, and a WebView2 bootstrapper
#      that is not Microsoft's: each time the installer refuses, silently, with the code 7, and leaves
#      nothing, neither of Polyvibe nor of Microsoft;
#   2. the same refusal in its window, in French, for the screenshot; then a download that never ends,
#      stopped by its button: nothing is left either;
#   3. the real addresses: both components are downloaded, verified and installed, then the program;
#   4. both there: an installer whose addresses lead nowhere installs all the same;
#   5. the runtime's framework alone, as an application of the Store leaves it: the rest is installed;
#   6. WebView2 taken away again, an update goes on without it, whether nothing or another file is at
#      its address, and that file is not run; stopped by the person, it leaves the version that was there.
#
# Usage: components-windows.ps1 -Output <folder>
param([Parameter(Mandatory)] [string] $Output)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '..\windows\tools.ps1')
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$work = Join-Path $env:RUNNER_TEMP 'polyvibe-components'
$app = Join-Path $env:LOCALAPPDATA 'Programs\Polyvibe'
if (Test-Path $app) { throw "Polyvibe is already on this machine: $app" }

# A failure does not stop the others from being looked for: they are counted at the end.
$script:failures = 0
function Assert([string] $Description, [scriptblock] $Condition) {
  if (& $Condition) { Write-Host "OK: $Description"; return }
  $script:failures += 1
  Write-Host "FAILED: $Description"
}

function Test-AppRuntime { [bool] (Get-AppxPackage -Name 'Microsoft.WindowsAppRuntime.1.5*') }

function Get-WebView2 {
  $client = 'Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'
  foreach ($key in "HKLM:\SOFTWARE\WOW6432Node\$client", "HKCU:\Software\$client") {
    $version = (Get-ItemProperty $key -ErrorAction SilentlyContinue).pv
    if ($version -and $version -ne '0.0.0.0') { return $version }
  }
}

# The least a package has to be for installer.ps1.
$package = Join-Path $work 'package'
New-Item -ItemType Directory -Force $package | Out-Null
function Set-Version([string] $Version) {
  # From the original each time: rcedit refuses to write twice in this one.
  Copy-Item -Force "$env:ProgramFiles\Git\cmd\git.exe" (Join-Path $package 'Polyvibe.exe')
  Set-PolyvibeVersion -Package $package -Version $Version -Build 1
}
Set-Version '1.0.0'

function New-Installer([string] $Name, [string[]] $Define) {
  $folder = Join-Path $work $Name
  & (Join-Path $PSScriptRoot '..\windows\installer.ps1') -Package $package -Output $folder `
    -Compression none -InstallerOnly -Define $Define | Out-Null
  Join-Path $folder 'Polyvibe-windows-x64-setup.exe'
}

function Install([string] $Setup, [string] $Name) {
  # As WinGet and an update do.
  $process = Start-Process -FilePath $Setup -PassThru -ArgumentList `
    '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/LANG=en', "/LOG=`"$Output\$Name.log`""
  $null = $process.Handle
  if (-not $process.WaitForExit(300000)) { throw "The installer still runs after five minutes ($Name)" }
  $process.ExitCode
}

function Assert-Refused([string] $Name, [string] $Setup, [string] $Sentence, [string] $Address) {
  $code = Install $Setup $Name
  $log = Get-Content -Raw "$Output\$Name.log"
  Assert "$Name`: the installer ends with the code 7 ($code)" { $code -eq 7 }
  Assert "$Name`: it says why, with Microsoft's address" { $log.Contains($Sentence) -and $log.Contains($Address) }
  Assert "$Name`: no program of Microsoft's was run" { $log -notmatch 'ended with the code' }
  Assert "$Name`: neither Polyvibe nor a component is there" {
    -not (Test-Path $app) -and -not (Test-AppRuntime) -and -not (Get-WebView2) }
}

# Its own installer takes WebView2 away, the machine's or the user's.
function Remove-WebView2 {
  foreach ($place in @(${env:ProgramFiles(x86)}, '--system-level'), @($env:LOCALAPPDATA, '--user-level')) {
    $own = Get-ChildItem "$($place[0])\Microsoft\EdgeWebView\Application\*\Installer\setup.exe" -ErrorAction SilentlyContinue |
      Select-Object -First 1
    if (-not $own) { continue }
    $removal = Start-Process -FilePath $own.FullName -PassThru -Wait -ArgumentList `
      '--uninstall', '--msedgewebview', $place[1], '--force-uninstall'
    Write-Host "WebView2 taken away ($($place[1])): code $($removal.ExitCode)"
  }
}

Write-Host "WebView2 at first: $(Get-WebView2); Windows App Runtime 1.5: $(Test-AppRuntime)"
Remove-WebView2
if ((Get-WebView2) -or (Test-AppRuntime)) { throw 'The machine still has a component: nothing here would be proved.' }

# 1.
$nowhere = 'https://polyvibe.invalid/none.exe'
$runtimeAddress = 'https://aka.ms/windowsappsdk/1.5/1.5.250108004/windowsappruntimeinstall-x64.exe'
$webView2Address = 'https://aka.ms/webview2installer'
$wrong = New-Installer 'wrong-hash' "AppRuntimeHash=$('0' * 64)"
Assert-Refused 'wrong-hash' $wrong 'The file downloaded for Windows App Runtime 1.5 could not be verified' $runtimeAddress
Assert-Refused 'no-file' (New-Installer 'no-file' "AppRuntimeUrl=$nowhere") `
  'Windows App Runtime 1.5, which Polyvibe needs, could not be downloaded' $runtimeAddress
Assert-Refused 'no-webview2' (New-Installer 'no-webview2' "WebView2Url=$nowhere") `
  'Microsoft Edge WebView2, which Polyvibe needs, could not be downloaded' $webView2Address
# Signed, and by someone else: Inno Setup's own installer. Then not signed at all: rcedit.
Assert-Refused 'other-signature' (New-Installer 'other-signature' `
    'WebView2Url=https://github.com/jrsoftware/issrc/releases/download/is-6_7_4/innosetup-6.7.4.exe') `
  'The file downloaded for Microsoft Edge WebView2 could not be verified' $webView2Address
Assert-Refused 'no-signature' (New-Installer 'no-signature' `
    'WebView2Url=https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe') `
  'The file downloaded for Microsoft Edge WebView2 could not be verified' $webView2Address

# 2. Enter answers each page: the shortcut, then Install.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace Polyvibe -Name Buttons -MemberDefinition @'
private delegate bool Visitor(IntPtr window, IntPtr parameter);
[DllImport("user32.dll")] private static extern bool EnumWindows(Visitor visitor, IntPtr parameter);
[DllImport("user32.dll")] private static extern bool EnumChildWindows(IntPtr parent, Visitor visitor, IntPtr parameter);
[DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetWindowTextW(IntPtr window, System.Text.StringBuilder text, int count);
[DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr window);
[DllImport("user32.dll")] private static extern bool PostMessageW(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);
// Presses the first button on screen that has one of these names (BM_CLICK), and returns its name.
public static string Press(string[] names) {
  string pressed = null;
  EnumWindows((top, _) => {
    if (IsWindowVisible(top)) EnumChildWindows(top, (child, __) => {
      var text = new System.Text.StringBuilder(256);
      GetWindowTextW(child, text, 256);
      var name = text.ToString().Replace("&", "");
      if (Array.IndexOf(names, name) < 0 || !IsWindowVisible(child)) return true;
      pressed = name;
      PostMessageW(child, 0x00F5, IntPtr.Zero, IntPtr.Zero);
      return false;
    }, IntPtr.Zero);
    return pressed == null;
  }, IntPtr.Zero);
  return pressed;
}
'@
$shell = New-Object -ComObject WScript.Shell

# Opens the installer's window until it refuses, the download stopped on the way if asked, and closes it.
# Whether it refused, and was still open then.
function Test-WindowRefusal([string] $Setup, [string] $Name, [switch] $Stop) {
  $log = "$Output\$Name.log"
  $window = Start-Process -FilePath $Setup -PassThru -ArgumentList '/LANG=fr', "/LOG=`"$log`""
  $has = { param($text) (Test-Path $log) -and [bool] (Select-String -Path $log -SimpleMatch $text -Quiet -ErrorAction SilentlyContinue) }
  $deadline = (Get-Date).AddSeconds(90)
  while (-not ($refused = & $has 'PrepareToInstall failed') -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 2
    if (-not (& $has 'Downloading ')) {
      if ($shell.AppActivate('Installation - Polyvibe')) { [System.Windows.Forms.SendKeys]::SendWait('{ENTER}') }
    } elseif ($Stop) {
      # The question it asks first, then the button: Windows' own Yes is in the machine's language.
      $pressed = [Polyvibe.Buttons]::Press(@('Oui', 'Yes'))
      if (-not $pressed) { $pressed = [Polyvibe.Buttons]::Press(@('Arrêter le téléchargement')) }
      Write-Host "$Name`: pressed '$pressed'"
    }
  }
  Start-Sleep -Seconds 1
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $bitmap.Save((Join-Path $Output "$Name.png"))
  $graphics.Dispose(); $bitmap.Dispose()
  $refused -and -not $window.HasExited
  # The window belongs to a copy the installer started.
  Get-CimInstance Win32_Process -Filter "ParentProcessId = $($window.Id)" | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
  if (-not $window.HasExited) { Stop-Process -Id $window.Id -Force -ErrorAction SilentlyContinue }
}

$stays = Test-WindowRefusal $wrong 'window'
Assert 'the window says it in French, and stays' {
  $stays -and (Get-Content -Raw "$Output\window.log").Contains('Impossible de vérifier que le fichier téléchargé pour Windows App Runtime 1.5') }
Assert 'and nothing was installed' { -not (Test-Path $app) -and -not (Test-AppRuntime) -and -not (Get-WebView2) }

# On this machine, a file that would take an hour: the time to stop it.
$slow = 'http://localhost:8514/slow.exe'
$server = Start-Job {
  $listener = New-Object System.Net.HttpListener
  $listener.Prefixes.Add('http://localhost:8514/')
  $listener.Start()
  $some = New-Object byte[] 16384
  while ($true) {
    $context = $listener.GetContext()
    try {
      $context.Response.ContentLength64 = 512MB
      while ($context.Request.HttpMethod -ne 'HEAD') {
        $context.Response.OutputStream.Write($some, 0, $some.Length)
        $context.Response.OutputStream.Flush()
        Start-Sleep -Milliseconds 100
      }
      $context.Response.Close()
    } catch { $context.Response.Abort() }
  }
}
$stays = Test-WindowRefusal (New-Installer 'stopped' "AppRuntimeUrl=$slow") 'stopped' -Stop
$log = Get-Content -Raw "$Output\stopped.log"
Assert 'stopped: the window says the download was stopped, with the address, and stays' {
  $stays -and $log.Contains('Windows App Runtime 1.5: Téléchargement annulé') -and $log.Contains($runtimeAddress) }
Assert 'stopped: nothing was run nor installed' {
  $log -notmatch 'ended with the code' -and -not (Test-Path $app) -and -not (Test-AppRuntime) -and -not (Get-WebView2) }

# 3.
$code = Install (New-Installer 'real' @()) 'real'
$log = Get-Content -Raw "$Output\real.log"
Assert "real: the installer ends well ($code)" { $code -eq 0 -and (Test-Path "$app\Polyvibe.exe") }
Assert 'real: both files are downloaded and verified' {
  $log.Contains('Verified: WindowsAppRuntimeInstall-x64.exe') -and $log.Contains('Verified: MicrosoftEdgeWebview2Setup.exe') }
Assert "real: both components are there (WebView2 $(Get-WebView2))" { (Test-AppRuntime) -and (Get-WebView2) }

# 4.
$code = Install (New-Installer 'present' "AppRuntimeUrl=$nowhere", "WebView2Url=$nowhere") 'present'
Assert "present: the installer ends well without a download ($code)" {
  $code -eq 0 -and (Get-Content -Raw "$Output\present.log") -notmatch 'Downloading ' }

# 5.
Get-AppxPackage | Where-Object Name -match 'AppRuntime' | Select-Object PackageFullName | Format-Table -Wrap | Out-Host
function Get-LifetimeManager { Get-AppxPackage -Name 'Microsoft.WinAppRuntime.DDLM.5001.*' | Where-Object Architecture -eq 'X64' }
Get-LifetimeManager | Remove-AppxPackage
if (Get-LifetimeManager) { throw 'The runtime is still whole: nothing would be proved.' }
Assert 'framework: it is there alone' { Test-AppRuntime }
$code = Install (Join-Path $work 'real\Polyvibe-windows-x64-setup.exe') 'framework'
Assert "framework: the runtime is completed ($code)" {
  $code -eq 0 -and (Get-LifetimeManager) -and
    (Get-Content -Raw "$Output\framework.log").Contains('Verified: WindowsAppRuntimeInstall-x64.exe') }

# 6.
Remove-WebView2
if (Get-WebView2) { throw 'WebView2 is still there: nothing would be proved.' }
$unsigned = 'https://github.com/electron/rcedit/releases/download/v2.0.0/rcedit-x64.exe'
foreach ($case in @('update-no-file', '1.1.0', $nowhere, 'Not downloaded: '), @('update-no-signature', '1.2.0', $unsigned, 'Not verified, deleted: ')) {
  $name, $version, $address, $reason = $case
  Set-Version $version
  $code = Install (New-Installer $name "WebView2Url=$address") $name
  $log = Get-Content -Raw "$Output\$name.log"
  Assert "$name`: the update is installed without WebView2 ($code)" {
    $code -eq 0 -and (Get-Item "$app\Polyvibe.exe").VersionInfo.ProductVersion -eq $version -and
      $log.Contains($reason) -and $log.Contains('The update goes on without Microsoft Edge WebView2') }
  Assert "$name`: nothing was run" { $log -notmatch 'ended with the code' -and -not (Get-WebView2) }
}
# Stopped by the person: the update stops too, where a failure would have let it go on.
$before = (Get-Item "$app\Polyvibe.exe").VersionInfo.ProductVersion
Set-Version '1.3.0'
$stays = Test-WindowRefusal (New-Installer 'update-stopped' "WebView2Url=$slow") 'update-stopped' -Stop
$log = Get-Content -Raw "$Output\update-stopped.log"
Assert "update-stopped: the version that was there stays ($before)" {
  $stays -and $log.Contains('Microsoft Edge WebView2: Téléchargement annulé') -and
    $log -notmatch 'ended with the code|The update goes on' -and
    (Get-Item "$app\Polyvibe.exe").VersionInfo.ProductVersion -eq $before -and
    -not (Get-ChildItem $app -Recurse -Filter '*.replaced') }
Stop-Job $server; Remove-Job -Force $server

if ($script:failures) { throw "$script:failures checks failed" }
