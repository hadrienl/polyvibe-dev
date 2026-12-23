# The toasts, the alert sounds and the taskbar's badge (#508) in the real window, with another
# application in front. The toasts are read back from Windows' own notification center, and answered
# as Windows does: by the COM class the application registered, called from another process.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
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

try {
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  # Read before it ends: without the handle its exit code is lost.
  $null = $process.Handle
  $null = Expect 'the sessions are shown' { param($r) $r.sessions -eq 3 } 240
  Start-Sleep -Seconds 2
  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  $null = Expect 'Polyvibe is in front' { param($r) $r.active }
  $key = Get-ChildItem $registered | Where-Object { $_.PSChildName -like 'com.hadrienl.VibeManager*' } | Select-Object -First 1
  if (-not $key) { Stop-Proof 'the application is not registered for notifications' }
  $identifier = $key.PSChildName
  $activator = $key.GetValue('CustomActivator')
  "Registered: $identifier, $activator, icon $($key.GetValue('IconUri'))"
  New-ProofSession 'Background'
  New-ProofSession 'Front'
  $other = Start-Process notepad.exe -PassThru
  Start-Sleep -Seconds 3

  Set-OtherInFront
  Ask 'ask Background'
  $toast = @(Wait-Toast 'a request in the background is notified' 1)[0]
  $toast
  if ($toast -notmatch 'Background') { Stop-Proof 'the toast does not name the session' }
  Start-Sleep -Seconds 1
  Save-Screen 'toast'
  $null = Get-Answer $toast 'allow'
  $null = Get-Answer $toast 'refuse'
  [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'openSession'))
  $null = Expect 'its button opens the right session' { param($r) $r.selected -eq 'Background' }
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
  $before = @((Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json).sounds).Count
  Ask 'ask Background'
  $toast = @(Wait-Toast 'the next request is notified' 1)[0]
  # Where Windows does not say whether it keeps quiet, its own sound is left to it.
  if ($toast -match 'silent="true"') {
    $null = Expect 'the user''s sound is played' {
      param($r) @($r.sounds).Count -eq $before + 1 -and @($r.sounds)[-1] -like '*.wav' }
  } else { '::warning title=Notifications (Windows)::Do Not Disturb is unknown here: the system plays its own sound.' }
  Start-Sleep -Seconds 1
  Save-Screen 'badge'
  [PolyvibeNotifications.Shell]::Activate($activator, $identifier, (Get-Answer $toast 'allow'))
  $null = Expect 'Allow answers it, without coming in front' {
    param($r) @($r.cards).Count -eq 0 -and -not $r.active }
  $null = Wait-Toast 'and its toast is gone' 0
} finally {
  foreach ($started in @($other, $process)) {
    if ($started -and -not $started.HasExited) { Stop-Process -Id $started.Id -Force }
  }
  Get-ChildItem $registered -ErrorAction SilentlyContinue |
    Where-Object { $_.PSChildName -like 'com.hadrienl.VibeManager.Isolated*' } | Remove-Item -Recurse
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
