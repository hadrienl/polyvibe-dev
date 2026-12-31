# What Narrator is given of Polyvibe's screens and where Tab goes (#500): the real window, walked by
# a client of UI Automation outside its process, one JSON per screen, judged by a11y-check.py.
#
# Run in Windows PowerShell 5.1, which has UIAutomationClient.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [switch] $ReportOnly,
  # Under Windows' high contrast.
  [switch] $Contrast,
  # Instead of the screens: what the fields do of what is typed in them (#887, fields-windows.ps1).
  [switch] $Fields,
  # Instead of the screens: a coordinator's children folded and unfolded (#914, children-windows.ps1).
  [switch] $Children
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes, Microsoft.VisualBasic
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$data = Join-Path $env:RUNNER_TEMP ("a11y-" + [guid]::NewGuid())
$project = Join-Path $data 'My project'
New-Item -ItemType Directory $project | Out-Null
$fixture = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json'
$python = (Get-Command python -ErrorAction Stop).Source
$made = Start-Process $python -NoNewWindow -Wait -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), '4', '2' `
  -RedirectStandardInput $fixture -RedirectStandardOutput (Join-Path $data 'sessions.json')
if ($made.ExitCode -ne 0) { throw 'The sessions were not written' }
$reportPath = Join-Path $data 'report.json'
$process = $null
$automation = [System.Windows.Automation.AutomationElement]
$utf8 = New-Object System.Text.UTF8Encoding $false

# High contrast on or off, as the setting does; and what the window announces, heard by a client.
Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes -TypeDefinition @'
using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Windows.Automation;
public static class A11y {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct HighContrast { public uint Size; public uint Flags; public IntPtr Scheme; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool SystemParametersInfo(uint action, uint size, ref HighContrast value, uint tell);
  public static bool SetContrast(bool on) {
    var value = new HighContrast();
    value.Size = (uint)Marshal.SizeOf(value);
    if (!SystemParametersInfo(0x42, value.Size, ref value, 0)) return false;
    value.Flags = on ? value.Flags | 1u : value.Flags & ~1u;
    return SystemParametersInfo(0x43, value.Size, ref value, 2);
  }
  public static readonly ConcurrentQueue<string> Heard = new ConcurrentQueue<string>();
  public static bool Listen(AutomationElement window) {
    var field = typeof(AutomationElementIdentifiers).GetField("NotificationEvent");
    if (field == null) return false;
    Automation.AddAutomationEventHandler((AutomationEvent)field.GetValue(null), window,
      TreeScope.Subtree, (sender, e) => {
        var text = e.GetType().GetProperty("DisplayString");
        Heard.Enqueue(text == null ? e.GetType().Name : (string)text.GetValue(e, null));
      });
    return true;
  }
}
'@

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 40) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  $raw = ''
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { break }
    try {
      $raw = [System.IO.File]::ReadAllText($reportPath)
      $r = $raw | ConvertFrom-Json
      if (& $Condition $r) { Write-Host "OK: $What"; return }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 100
  }
  Save-Screen 'failed'
  # What the agent said, or that it said nothing, and whether it is there.
  Get-ChildItem (Join-Path $data 'AgentActivity') -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Host "$($_.Name), $($_.Length) bytes, written at $($_.LastWriteTime.ToString('HH:mm:ss.fff'))"
    Get-Content $_.FullName -ErrorAction SilentlyContinue | Out-Host
  }
  Get-CimInstance Win32_Process -Filter "ParentProcessId = $($process.Id)" -ErrorAction SilentlyContinue |
    ForEach-Object { Write-Host "process $($_.ProcessId), since $($_.CreationDate.ToString('HH:mm:ss.fff')): $($_.CommandLine)" }
  Get-Content (Join-Path $Output 'app.err.log') -Tail 40 -ErrorAction SilentlyContinue
  if ($process.HasExited) { throw "The application ended, exit code $($process.ExitCode) ($What)" }
  throw "FAILED: $What`n$raw"
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line, $utf8)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}
function Send([string] $Keys) { [System.Windows.Forms.SendKeys]::SendWait($Keys) }

# What is read of each element, in one request for the whole tree.
$cache = New-Object System.Windows.Automation.CacheRequest
foreach ($property in @('NameProperty', 'ControlTypeProperty', 'ClassNameProperty', 'HelpTextProperty',
    'IsEnabledProperty', 'IsKeyboardFocusableProperty', 'IsOffscreenProperty', 'RuntimeIdProperty', 'AutomationIdProperty')) {
  $cache.Add($automation::$property)
}
$cache.Add([System.Windows.Automation.TogglePattern]::ToggleStateProperty)
$cache.Add([System.Windows.Automation.SelectionItemPattern]::IsSelectedProperty)
$cache.Add([System.Windows.Automation.ExpandCollapsePattern]::ExpandCollapseStateProperty)

function Describe($element) {
  $c = $element.Cached
  $states = @()
  foreach ($state in @(
      $element.GetCachedPropertyValue([System.Windows.Automation.TogglePattern]::ToggleStateProperty, $true),
      $element.GetCachedPropertyValue([System.Windows.Automation.ExpandCollapsePattern]::ExpandCollapseStateProperty, $true))) {
    if ($state -ne $automation::NotSupported) { $states += "$state" }
  }
  if ($element.GetCachedPropertyValue([System.Windows.Automation.SelectionItemPattern]::IsSelectedProperty, $true) -eq $true) { $states += 'selected' }
  [ordered]@{
    id = ($element.GetCachedPropertyValue($automation::RuntimeIdProperty) -join '.')
    role = ($c.ControlType.ProgrammaticName -replace '^ControlType\.', '')
    name = "$($c.Name)"; description = "$($c.HelpText)"; path = "$($c.ClassName)"
    showing = -not $c.IsOffscreen; enabled = $c.IsEnabled; focusable = $c.IsKeyboardFocusable
    states = @($states); automationId = "$($c.AutomationId)"
  }
}
function Get-Window([string] $Title) {
  $window = $automation::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.AndCondition @(
      (New-Object System.Windows.Automation.PropertyCondition $automation::ProcessIdProperty, $process.Id),
      (New-Object System.Windows.Automation.PropertyCondition $automation::NameProperty, $Title))))
  if (-not $window) { throw "No window named $Title" }
  $window
}
function Get-Tree([string] $Title) {
  $window = Get-Window $Title
  $scope = $cache.Activate()
  try {
    $found = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition)
  } finally { $scope.Dispose() }
  # The title bar's own buttons are the system's.
  @($found | ForEach-Object { Describe $_ } | Where-Object { $_.automationId -notin 'Minimize', 'Maximize', 'Close', 'TitleBar', 'SystemMenuBar' })
}
function Get-Focus {
  $scope = $cache.Activate()
  try { Describe $automation::FocusedElement } finally { $scope.Dispose() }
}
function Save-Tree([string] $Name, [string] $Title = 'Polyvibe', [switch] $NoTabs) {
  $started = Get-Date
  $screen = [ordered]@{ screen = $Name; elements = @(Get-Tree $Title) }
  $seconds = [Math]::Round(((Get-Date) - $started).TotalSeconds, 1)
  Save-Screen $Name
  if (-not $NoTabs) {
    $stops = @()
    $screen.cycled = $false
    for ($index = 0; $index -lt 90; $index++) {
      Send '{TAB}'
      Start-Sleep -Milliseconds 80
      $focus = Get-Focus
      if ($stops.Count -gt 1 -and $focus.id -eq $stops[0].id) { $screen.cycled = $true; break }
      $stops += [ordered]@{ id = $focus.id; role = $focus.role; name = $focus.name }
    }
    $screen.tabs = $stops
  }
  [System.IO.File]::WriteAllText((Join-Path $Output "$Name.json"), ($screen | ConvertTo-Json -Depth 5), $utf8)
  Write-Host "taken: $Name, $($screen.elements.Count) elements in $seconds s"
}

try {
  if ($Contrast -and -not [A11y]::SetContrast($true)) { throw 'High contrast could not be turned on' }
  $env:VIBE_DATA_DIRECTORY = $data
  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold'
  $env:POLYVIBE_CREATION_REPORT = $reportPath
  $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
  $null = $process.Handle
  Expect 'the sessions are shown' { param($r) $r.sessions -eq 4 } 240
  Start-Sleep -Seconds 2
  [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
  Expect 'Polyvibe is in front' { param($r) $r.active }
  Expect 'the contrast is the system''s' { param($r) $r.increasedContrast -eq [bool] $Contrast }
  if ($Fields) {
    . (Join-Path $PSScriptRoot 'fields-windows.ps1')
    Test-Fields
    return
  }
  if ($Children) {
    . (Join-Path $PSScriptRoot 'children-windows.ps1')
    Test-Children
    return
  }
  Save-Tree 'main'

  Send '^+n'
  Expect 'the draft opens' { param($r) $r.stage -eq 'draft' -and $r.promptFocused }
  Ask "folder $project"
  Send 'Reader'
  Expect 'it can be created' { param($r) $r.prompt -eq 'Reader' -and $r.canCreate }
  Save-Tree 'draft'
  Send '^+n'
  # The report is written four times a second: it may still tell of Tab's last stops.
  Start-Sleep -Milliseconds 700
  Expect 'the prompt has the keyboard again' { param($r) $r.promptFocused }
  Send '{ENTER}'
  Expect 'the session runs' { param($r) $r.selected -eq 'Reader' -and $r.listening -contains 'Reader' }
  Start-Sleep -Seconds 1
  Save-Tree 'session'
  Ask 'focus composer'
  Expect 'the caret is in the composer' { param($r) $r.composerFocused }
  Send 'Thank you'
  Expect 'the reply is written' { param($r) $r.composerDraft -ceq 'Thank you' }
  Send '{ENTER}'
  Expect 'the agent has the reply' { param($r) $r.echoes -ccontains 'Thank you' }

  # The aside (#921): its button pressed as a screen reader does, its question asked from its field,
  # then read in a window of its own, which has a tree of its own. The control under a message has the
  # same name: the title bar's is the highest.
  $button = (Get-Window 'Polyvibe').FindAll([System.Windows.Automation.TreeScope]::Descendants,
    (New-Object System.Windows.Automation.AndCondition @(
      (New-Object System.Windows.Automation.PropertyCondition $automation::ControlTypeProperty, ([System.Windows.Automation.ControlType]::Button)),
      (New-Object System.Windows.Automation.PropertyCondition $automation::NameProperty, 'Aside')))) |
    Sort-Object { $_.Current.BoundingRectangle.Top } | Select-Object -First 1
  if (-not $button) { throw 'No button named Aside' }
  $button.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
  Expect 'the aside opens' { param($r) $r.aside.open -and $r.aside.hasKeyboard }
  $focus = Get-Focus
  if ($focus.name -cne 'Question to the aside') { throw "The aside's field is called $($focus.name)" }
  Send 'Is it safe'
  Expect 'the question is written' { param($r) $r.aside.field -ceq 'Is it safe' }
  Send '{ENTER}'
  Expect 'the aside answers' { param($r) @($r.aside.messages).Count -eq 2 -and -not $r.aside.answering }
  Ask 'aside detach'
  Expect 'the aside is in its window' { param($r) $r.aside.detached }
  Start-Sleep -Seconds 1
  Save-Tree 'aside' ([System.IO.File]::ReadAllText($reportPath) | ConvertFrom-Json).aside.title
  Ask 'aside attach'
  Expect 'the aside is under its button' { param($r) $r.aside.open -and -not $r.aside.detached -and $r.aside.hasKeyboard }
  Send '{ESC}'
  Expect 'the aside closes' { param($r) -not $r.aside.open }

  Send '^+p'
  Expect 'Open Quickly opens' { param($r) $r.stage -eq 'quickOpen' -and $r.quickFocused }
  Send 'Session'
  Expect 'it finds' { param($r) @($r.quickRows).Count -gt 0 }
  Save-Tree 'quick-open' -NoTabs
  Send '{ENTER}'
  Expect 'it goes to the session' { param($r) $r.stage -eq 'none' -and $r.selected -ne 'Reader' }

  Ask 'ask Reader'
  Expect 'the request is in the palette' { param($r) (@($r.cards) -join ',') -eq 'Reader' }
  Start-Sleep -Seconds 1
  Save-Tree 'palette' -NoTabs
  # The sidebar folded, a button of the title bar says it (#922), which the keyboard reaches.
  Send '%+(0)'
  Expect 'a button says it, the sidebar folded' {
    param($r) -not $r.sidebarShown -and $r.requestsButton -ceq 'Pending requests: 1' }
  Save-Tree 'requests-button' -NoTabs
  foreach ($stop in 1..60) {
    if ((Get-Focus).name -ceq 'Pending requests: 1') { break }
    Send '{TAB}'
    Start-Sleep -Milliseconds 150
  }
  if ((Get-Focus).name -cne 'Pending requests: 1') { throw 'Tab does not reach the requests'' button' }
  Write-Host 'OK: Tab reaches the requests'' button'
  Send '{ENTER}'
  Expect 'it shows the palette' { param($r) $r.sidebarShown -and $r.requestsButton -ceq '' }

  if ([A11y]::Listen((Get-Window 'Polyvibe'))) {
    Ask 'announce Heard by Narrator'
    Expect 'it is announced' { param($r) $r.announced -eq 'Heard by Narrator' }
    Start-Sleep -Seconds 2
    $heard = @([A11y]::Heard.ToArray())
    if ($heard -cnotcontains 'Heard by Narrator') { throw "The announcement was not heard: $($heard -join ' | ')" }
    Write-Host 'OK: the announcement is heard by a client of UI Automation'
  } else { throw 'This .NET Framework has no notification event' }

  Ask 'sample 8'
  Start-Sleep -Seconds 2
  Save-Tree 'conversation' -NoTabs
  $texts = @(Get-Tree 'Polyvibe' | ForEach-Object { $_.name })
  foreach ($sentence in 'can you check the parser?', 'no longer crashes on an empty file') {
    if (-not ($texts | Where-Object { $_.Contains($sentence) })) { throw "The conversation is not read: $sentence" }
  }
  Write-Host 'OK: the answer is read'

  $pages = ([System.IO.File]::ReadAllText($reportPath) | ConvertFrom-Json).settingsPages
  for ($page = 0; $page -lt $pages; $page++) {
    Ask "settings $page"
    Start-Sleep -Seconds $(if ($page -eq 0) { 4 } else { 2 })
    Save-Tree ('settings-{0:00}' -f $page) 'Settings' -NoTabs:($page -ne 0)
  }
  if ($process.HasExited) { throw "The application ended, exit code $($process.ExitCode)" }
} finally {
  if ($Contrast) { [A11y]::SetContrast($false) | Out-Null }
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
$judge = @((Join-Path $PSScriptRoot 'a11y-check.py'), $Output)
if ($ReportOnly) { $judge += '--report-only' }
& $python @judge
if ($LASTEXITCODE -ne 0) { throw 'The accessible tree has problems: see above' }
