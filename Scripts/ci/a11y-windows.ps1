# What Narrator is given of Polyvibe's screens and where Tab goes (#500): the real window, walked by
# a client of UI Automation outside its process, one JSON per screen, judged by a11y-check.py.
#
# Run in Windows PowerShell 5.1, which has UIAutomationClient.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [switch] $ReportOnly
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
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'creation-sessions.py') + '"'), '4' `
  -RedirectStandardInput $fixture -RedirectStandardOutput (Join-Path $data 'sessions.json')
if ($made.ExitCode -ne 0) { throw 'The sessions were not written' }
$reportPath = Join-Path $data 'report.json'
$process = $null
$automation = [System.Windows.Automation.AutomationElement]
$utf8 = New-Object System.Text.UTF8Encoding $false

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
function Get-Tree([string] $Title) {
  $window = $automation::RootElement.FindFirst([System.Windows.Automation.TreeScope]::Children,
    (New-Object System.Windows.Automation.AndCondition @(
      (New-Object System.Windows.Automation.PropertyCondition $automation::ProcessIdProperty, $process.Id),
      (New-Object System.Windows.Automation.PropertyCondition $automation::NameProperty, $Title))))
  if (-not $window) { throw "No window named $Title" }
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
  Save-Tree 'main'

  Send '^+n'
  Expect 'the draft opens' { param($r) $r.stage -eq 'draft' -and $r.promptFocused }
  Ask "folder $project"
  Send 'Reader'
  Expect 'it can be created' { param($r) $r.prompt -eq 'Reader' -and $r.canCreate }
  Save-Tree 'draft'
  Send '^+n'
  Expect 'the prompt has the keyboard again' { param($r) $r.promptFocused }
  Send '{ENTER}'
  Expect 'the session runs' { param($r) $r.selected -eq 'Reader' -and $r.listening -contains 'Reader' }
  Start-Sleep -Seconds 1
  Save-Tree 'session'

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
  if ($process.HasExited) { throw "The application ended, exit code $($process.ExitCode)" }
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $data -ErrorAction SilentlyContinue
}
$judge = @((Join-Path $PSScriptRoot 'a11y-check.py'), $Output)
if ($ReportOnly) { $judge += '--report-only' }
& $python @judge
if ($LASTEXITCODE -ne 0) { throw 'The accessible tree has problems: see above' }
