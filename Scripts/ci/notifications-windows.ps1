# The toasts, the alert sounds and the taskbar's badge (#508) in the real window, with another
# application in front, Do Not Disturb off then on. The toasts are read back from Windows' own
# notification center. The first is answered by a real click on its banner; the others as Windows
# does, by the COM class the application registered, called from another process.
#
# -Locks ends by locking the session, where "Allow" must not answer. Nothing unlocks it again: only
# for a machine that has nothing left to do on its screen.
#
# -ServiceStopped checks something else, alone (#839): Polyvibe started while Windows' notification
# service is stopped works, and finds its notifications again once the service is back.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [switch] $Locks,
  [switch] $ServiceStopped
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PolyvibeNotifications {
  [ComImport, Guid("53E31837-6600-4A81-9395-75CFFE746F94"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface INotificationActivationCallback {
    void Activate([MarshalAs(UnmanagedType.LPWStr)] string id, [MarshalAs(UnmanagedType.LPWStr)] string arguments, IntPtr data, uint count);
  }
  public static class Shell {
    [DllImport("ntdll.dll")]
    static extern int NtQueryWnfStateData(ref ulong name, IntPtr type, IntPtr scope, out uint stamp, out uint data, ref uint size);
    [DllImport("user32.dll")]
    public static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")]
    static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")]
    static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);
    // What the shell publishes of Do Not Disturb, 0 when it is off: what Polyvibe reads on Windows
    // 10, and while the notification service is stopped.
    public static bool IsQuiet() {
      ulong name = 0x0D83063EA3BF1C75;
      uint stamp, data, size = 4;
      int status = NtQueryWnfStateData(ref name, IntPtr.Zero, IntPtr.Zero, out stamp, out data, ref size);
      if (status != 0) throw new InvalidOperationException("Do Not Disturb cannot be read: " + status);
      return data != 0;
    }
    [DllImport("user32.dll")]
    static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
    public static void OpenNotificationCenter() {
      keybd_event(0x5B, 0, 0, UIntPtr.Zero);
      keybd_event(0x4E, 0, 0, UIntPtr.Zero);
      keybd_event(0x4E, 0, 2, UIntPtr.Zero);
      keybd_event(0x5B, 0, 2, UIntPtr.Zero);
    }
    public static void Click(int x, int y) {
      SetCursorPos(x, y);
      System.Threading.Thread.Sleep(300);
      mouse_event(2, 0, 0, 0, UIntPtr.Zero);
      mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
    [DllImport("ole32.dll")]
    static extern int CoCreateInstance(ref Guid type, IntPtr outer, uint context, ref Guid id, [MarshalAs(UnmanagedType.IUnknown)] out object made);
    [DllImport("ole32.dll")]
    static extern int CoAllowSetForegroundWindow([MarshalAs(UnmanagedType.IUnknown)] object made, IntPtr reserved);
    // CLSCTX_LOCAL_SERVER, as Windows calls it: the running process answers.
    public static void Activate(string type, string id, string arguments) {
      Guid wanted = new Guid(type), unknown = new Guid("00000000-0000-0000-C000-000000000046");
      object made;
      Marshal.ThrowExceptionForHR(CoCreateInstance(ref wanted, IntPtr.Zero, 4, ref unknown, out made));
      CoAllowSetForegroundWindow(made, IntPtr.Zero);
      ((INotificationActivationCallback)made).Activate(id, arguments, IntPtr.Zero, 0);
    }
  }
}
'@
[PolyvibeNotifications.Shell]::SetProcessDPIAware() | Out-Null
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("notifications-" + [guid]::NewGuid())
$project = Join-Path $data 'My project'
New-Item -ItemType Directory $project | Out-Null
$fixtures = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests'
$python = (Get-Command python -ErrorAction Stop).Source
$made = Start-Process $python -NoNewWindow -Wait -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), '3' `
  -RedirectStandardInput (Join-Path $fixtures 'VibePersistenceTests\Fixtures\mac-sessions.json') `
  -RedirectStandardOutput (Join-Path $data 'sessions.json')
if ($made.ExitCode -ne 0) { throw 'The sessions were not written' }
$reportPath = Join-Path $Output 'report.json'
Remove-Item $reportPath, "$reportPath.command" -ErrorAction SilentlyContinue
$registered = 'HKCU:\Software\Classes\AppUserModelId'
$process = $null
$other = $null

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "notifications-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Stop-Proof([string] $What) {
  Save-Screen 'failed'
  Get-Content $reportPath -Raw -ErrorAction SilentlyContinue
  Get-Content (Join-Path $Output 'app.err.log') -Tail 40 -ErrorAction SilentlyContinue
  throw "FAILED: $What"
}
# Waits for the report to meet `$Condition`, thirty seconds at most; gives the report back.
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 30) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { Stop-Proof "the application ended, exit code $($process.ExitCode) ($What)" }
    try {
      $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if (& $Condition $r) { Write-Host "OK: $What"; return $r }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 100
  }
  Stop-Proof $What
}
function Get-SoundCount {
  return @((Expect 'the sounds are read' { param($r) $null -ne $r.sounds }).sounds).Count
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}
function Send([string] $Keys) { [System.Windows.Forms.SendKeys]::SendWait($Keys) }
# The toasts of the application in the notification center, as XML. Windows PowerShell projects
# WinRT; PowerShell 7 no longer does.
function Get-Toast {
  $script = "[Windows.UI.Notifications.ToastNotificationManager,Windows.UI.Notifications,ContentType=WindowsRuntime] | Out-Null; " +
    "[Windows.UI.Notifications.ToastNotificationManager]::History.GetHistory('$identifier') | ForEach-Object { `$_.Content.GetXml() }"
  return @(powershell.exe -NoProfile -Command $script | Where-Object { $_ })
}
function Wait-Toast([string] $What, [int] $Count) {
  foreach ($attempt in 1..20) {
    $toasts = @(Get-Toast)
    if ($toasts.Count -eq $Count) { Write-Host "OK: $What"; return $toasts }
    Start-Sleep -Milliseconds 500
  }
  $toasts
  Stop-Proof "$What ($($toasts.Count) toasts)"
}
function Get-Answer([string] $Toast, [string] $Action) {
  if ($Toast -notmatch "`"($Action\|[0-9a-f]+)`"") { Stop-Proof "the toast has no $Action`: $Toast" }
  return $Matches[1]
}
function Invoke-Corner([int] $Right, [int] $Bottom) {
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  [PolyvibeNotifications.Shell]::Click($screen.Right - $Right, $screen.Bottom - $Bottom)
}
# Turns Do Not Disturb on or off by the bell of the notification center, empty then; false when
# Windows does not say it is done. A new machine may start with it on. UI Automation sees nothing of the shell's windows from here: they are
# found by their place, at 100 %.
function Set-Quiet([bool] $On) {
  if ([PolyvibeNotifications.Shell]::IsQuiet() -eq $On) { return $true }
  $script:switchedAt = Get-Date
  # The key of Windows and N.
  [PolyvibeNotifications.Shell]::OpenNotificationCenter()
  Start-Sleep -Seconds 2
  Invoke-Corner 41 379
  Start-Sleep -Seconds 1
  Save-Screen "center-$On"
  Send '{ESC}'
  Start-Sleep -Seconds 1
  return [PolyvibeNotifications.Shell]::IsQuiet() -eq $On
}
# Whether a banner is on the screen: one gray around its buttons, light or dark as the shell is, over
# the white of the others or the black of a console.
function Test-Banner {
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bitmap = New-Object System.Drawing.Bitmap 364, 238
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($screen.Right - 380, $screen.Bottom - 238, 0, 0, $bitmap.Size)
    # Under the text, then beside the buttons.
    $points = @(@(20, 104), @(150, 104), @(340, 104), @(10, 140), @(354, 140))
    $shades = @($points | ForEach-Object { $bitmap.GetPixel($_[0], $_[1]).GetBrightness() * 255 } | Sort-Object)
    $isGray = ($shades[0] -gt 200 -and $shades[-1] -lt 250) -or ($shades[0] -gt 20 -and $shades[-1] -lt 60)
    return $isGray -and ($shades[-1] - $shades[0]) -lt 6
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
# Waits for a banner; it stays five seconds.
function Wait-Banner {
  $deadline = (Get-Date).AddSeconds(8)
  while ((Get-Date) -lt $deadline) {
    if (Test-Banner) { Start-Sleep -Milliseconds 600; Save-Screen 'banner'; return $true }
    Start-Sleep -Milliseconds 100
  }
  return $false
}
function New-ProofSession([string] $Name) {
  Send '^+n'
  $null = Expect 'a draft opens' { param($r) $r.stage -eq 'draft' -and $r.promptFocused -and -not $r.prompt }
  Ask "folder $project"
  Send $Name
  $null = Expect "$Name can be created" { param($r) $r.prompt -eq $Name -and $r.canCreate }
  Send '{ENTER}'
  $null = Expect "$Name runs" {
    param($r) $r.stage -eq 'none' -and $r.selected -eq $Name -and $r.running -contains $Name -and
      $r.listening -contains $Name }
}
function Set-OtherInFront {
  [Microsoft.VisualBasic.Interaction]::AppActivate($other.Id) | Out-Null
  $null = Expect 'another application is in front' { param($r) -not $r.active }
}
# The notification service of this user. Disabled while it is stopped, which does not keep every call
# from starting it again: whether it stayed stopped is checked before each start.
$service = @(Get-Service 'WpnUserService_*')[0]
function Set-ServiceStart([int] $Start) {
  Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$($service.Name)" Start $Start
}
# On the runner the service crashes as Do Not Disturb is switched (QuietHours.dll), and Windows has
# it start again later, even one stopped meanwhile: after 1 second the first time, 16 at most. That
# is let pass first.
$switchedAt = [DateTime]::MinValue
function Stop-Notification {
  if (-not $service) { throw 'No notification service was found for this user' }
  while (((Get-Date) - $script:switchedAt).TotalSeconds -lt 30) { Start-Sleep -Milliseconds 500 }
  Set-ServiceStart 4
  Stop-Service $service.Name -Force
  $service.WaitForStatus('Stopped', [TimeSpan]::FromSeconds(30))
}
function Confirm-Stopped {
  $service.Refresh()
  if ($service.Status -ne 'Stopped') { Stop-Proof "the service is $($service.Status): nothing is proven" }
}
function Start-Notification {
  Set-ServiceStart 2
  Start-Service $service.Name
  $service.WaitForStatus('Running', [TimeSpan]::FromSeconds(30))
}

try {
  if ($ServiceStopped) { $isQuiet = Set-Quiet $true; Stop-Notification; "OK: $($service.Name) is stopped" }
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  # Another proof, stopped by force, leaves its own copy registered: this one's is the new one.
  $earlier = @(Get-ChildItem $registered -ErrorAction SilentlyContinue | ForEach-Object { $_.PSChildName })
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  $null = Expect 'the sessions are shown' { param($r) $r.sessions -eq 3 } 240
  Start-Sleep -Seconds 2
  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  $null = Expect 'Polyvibe is in front' { param($r) $r.active }
  $key = Get-ChildItem $registered | Where-Object { $_.PSChildName -like 'com.hadrienl.VibeManager.Isolated*' -and $_.PSChildName -notin $earlier } | Select-Object -First 1
  if (-not $key) { Stop-Proof 'the application is not registered for notifications' }
  $identifier = $key.PSChildName
  $activator = $key.GetValue('CustomActivator')
  "Registered: $identifier, $activator, icon $($key.GetValue('IconUri'))"
  New-ProofSession 'Background'
  if ($ServiceStopped) { New-ProofSession 'Third' }
  New-ProofSession 'Front'
  $other = Start-Process notepad.exe -PassThru
  Start-Sleep -Seconds 3

  if ($ServiceStopped) {
    Set-OtherInFront
    $before = Get-SoundCount
    "Do Not Disturb, on before the stop: $isQuiet; published now: $([PolyvibeNotifications.Shell]::IsQuiet())"
    Ask 'ask Background'
    $null = Expect 'without the service, a request is still counted and shown' {
      param($r) @($r.cards).Count -eq 1 }
    # Longer than two of its tries: the window answers all along, and nothing was started again.
    Start-Sleep -Seconds 12
    Confirm-Stopped
    if ($isQuiet) {
      if ((Get-SoundCount) -ne $before) { Stop-Proof 'a sound was played without the service, during Do Not Disturb' }
      'OK: nothing is heard without the service during Do Not Disturb'
    } else { '::warning title=Notifications (Windows)::Do Not Disturb could not be turned on before the launch: its silence without the service is not proven.' }
    [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
    $null = Expect 'the window still answers' { param($r) $r.active } 5
    Set-OtherInFront
    Save-Screen 'service-stopped'
    Start-Notification
    'OK: the service runs again'
    $toast = @(Wait-Toast 'the request that waits is notified, Polyvibe not started again' 1)[0]
    [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'allow'))
    $null = Expect 'its toast answers it' { param($r) @($r.cards).Count -eq 0 }
    $null = Wait-Toast 'and is gone' 0
    $isAudible = Set-Quiet $false
    Set-OtherInFront
    Ask 'ask Background'
    $toast = @(Wait-Toast 'the next request is notified' 1)[0]
    if ($toast -notmatch 'Background') { Stop-Proof 'the toast does not name the session' }
    Save-Screen 'service-back'

    # Stopped while Polyvibe runs: a new request is what finds it out.
    Stop-Notification
    $before = Get-SoundCount
    Ask 'ask Third'
    $null = Expect 'stopped while Polyvibe runs, a request is shown in the window' {
      param($r) @($r.cards).Count -eq 2 }
    if ($isAudible) {
      $null = Expect 'and heard, played by Polyvibe' { param($r) @($r.sounds).Count -eq $before + 1 }
    } else { '::warning title=Notifications (Windows)::Do Not Disturb could not be turned off here: the sound without the service is not proven.' }
    Start-Sleep -Seconds 2
    Ask 'allow first'
    $null = Expect 'the one notified before is answered meanwhile' {
      param($r) @($r.cards).Count -eq 1 -and @($r.cards)[0] -eq 'Third' }
    Confirm-Stopped
    Start-Notification
    # Read before Polyvibe asks again: whether Windows itself kept the toast of the answered one.
    if (@(Get-Toast) -match 'Background') { 'OK: Windows kept the toast of the answered request' }
    else { '::warning title=Notifications (Windows)::The toast of the answered request was not seen after the service came back: its removal by Polyvibe is not proven.' }
    $toast = ''
    foreach ($attempt in 1..60) {
      $toasts = @(Get-Toast)
      if ($toasts.Count -eq 1 -and $toasts[0] -match 'Third') { $toast = $toasts[0]; break }
      Start-Sleep -Milliseconds 500
    }
    if (-not $toast) { $toasts; Stop-Proof 'the service stopped while Polyvibe runs: the request that waits is not the only one notified after it' }
    'OK: the service back, the request that waits is the only one notified'
    [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'allow'))
    $null = Expect 'and its toast answers it' { param($r) @($r.cards).Count -eq 0 }
    return
  }

  $isAudible = Set-Quiet $false
  if (-not $isAudible) { '::warning title=Notifications (Windows)::Do Not Disturb could not be turned off here: the sounds are not proven.' }
  Set-OtherInFront
  Ask 'ask Background'
  if (Wait-Banner) {
    'OK: a request in the background shows a banner'
    # "Open Session", the last of its three buttons.
    Invoke-Corner 85 102
    $null = Expect 'a real click on its button opens the right session, in front' {
      param($r) $r.selected -eq 'Background' -and $r.active }
  } else {
    $toast = @(Wait-Toast 'a request in the background is notified' 1)[0]
    $toast
    if ($toast -notmatch 'Background') { Stop-Proof 'the toast does not name the session' }
    Start-Sleep -Seconds 1
    Save-Screen 'toast'
    $null = Get-Answer $toast 'allow'
    $null = Get-Answer $toast 'refuse'
    [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'openSession'))
    $null = Expect 'its button opens the right session' { param($r) $r.selected -eq 'Background' }
    '::warning title=Notifications (Windows)::No banner was found on the screen: the answer was given by the COM class.'
  }
  Save-Screen 'opened'

  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  $null = Expect 'Polyvibe is in front again' { param($r) $r.active }
  Send '^+p'
  $null = Expect 'Open Quickly opens' { param($r) $r.quickFocused }
  Send 'Front'
  $null = Expect 'the other session is found' { param($r) @($r.quickRows)[0] -eq 'Front' }
  Send '{ENTER}'
  $null = Expect 'the other session is selected' { param($r) $r.selected -eq 'Front' }
  Ask 'allow first'
  $null = Expect 'the request is answered' { param($r) @($r.cards).Count -eq 0 }
  $null = Wait-Toast 'its toast is gone' 0

  Set-OtherInFront
  Ask "import $(Resolve-Path (Join-Path $fixtures 'VibeDesktopSpeechTests\Fixtures\tone.mp3'))"
  $null = Expect 'an MP3 is imported, and is the alert sound' {
    param($r) $r.alertSound -like 'custom*' -and -not $r.soundProblem }
  if ($isAudible) {
    $null = Expect 'it is played once imported' { param($r) @($r.sounds)[-1] -like '*.wav' }
  }
  $before = @((Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).sounds).Count
  Ask 'ask Background'
  $toast = @(Wait-Toast 'the next request is notified' 1)[0]
  if ($toast -notmatch 'silent="true"') { Stop-Proof "the system plays its own sound too: $toast" }
  if ($isAudible) {
    $null = Expect 'the user''s sound is played' {
      param($r) @($r.sounds).Count -eq $before + 1 -and @($r.sounds)[-1] -like '*.wav' }
  }
  Start-Sleep -Seconds 1
  Save-Screen 'badge'
  [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'allow'))
  $null = Expect 'Allow answers it, without coming in front' {
    param($r) @($r.cards).Count -eq 0 -and -not $r.active }
  $null = Wait-Toast 'and its toast is gone' 0

  if (Set-Quiet $true) {
    'OK: Do Not Disturb is on'
    Set-OtherInFront
    $before = @((Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).sounds).Count
    Ask 'ask Background'
    if (Wait-Banner) { Stop-Proof 'a banner is shown during Do Not Disturb' }
    $null = Wait-Toast 'a request goes to the notification center during Do Not Disturb' 1
    $null = Expect 'and nothing is heard' { param($r) @($r.sounds).Count -eq $before }
    if (-not $Locks) {
      # Left as a new machine is, for the proofs that follow: no toast, no Do Not Disturb.
      Ask 'allow first'
      $null = Wait-Toast 'answered, its toast is gone' 0
      if (-not (Set-Quiet $false)) { '::warning title=Notifications (Windows)::Do Not Disturb could not be turned off again.' }
    }
  } else {
    '::warning title=Notifications (Windows)::Do Not Disturb could not be turned on here: not proven.'
  }

  if ($Locks) {
    if (-not (Get-Toast)) { Ask 'ask Background' }
    $toast = @(Wait-Toast 'a request waits' 1)[0]
    rundll32.exe user32.dll,LockWorkStation
    Start-Sleep -Seconds 5
    "The lock screen's process: $((Get-Process LogonUI -ErrorAction SilentlyContinue).Id)"
    [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'allow'))
    $null = Expect 'Allow opens the session from the lock screen' { param($r) $r.selected -eq 'Background' }
    Start-Sleep -Seconds 2
    # The palette leaves out the request of the session on screen; its composer waits for the answer.
    $null = Expect 'and does not answer: the request waits' { param($r) -not $r.composerReady -and -not $r.outcome }
  }
} finally {
  foreach ($started in @($other, $process)) {
    if ($started -and -not $started.HasExited) { Stop-Process -Id $started.Id -Force -ErrorAction SilentlyContinue }
  }
  Get-ChildItem $registered -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -like 'com.hadrienl.VibeManager.Isolated*' } | Remove-Item -Recurse -ErrorAction SilentlyContinue
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
  if ($ServiceStopped -and $service) { Start-Notification }
}
