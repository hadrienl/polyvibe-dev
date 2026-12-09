# The proof window of #491 on Windows, launched for real in the runner's desktop session, in light
# then dark. Each run measures itself, is screenshotted while it holds its window open, and quits on
# its own. A run that fails says so; the other still runs.
#
# Usage: interface-proof-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
New-Item -ItemType Directory -Force $Output | Out-Null

# The window is started with Windows' own folders only on its PATH, as on a machine without Swift:
# every DLL it loads comes from its own folder, the package published for people to try.
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"

$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
"Screen: $($screen.Width) x $($screen.Height)"
$script:failed = $false

function Save-Screenshot([string] $Path) {
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

# Applications' light or dark theme, as Settings > Personalization > Colors sets it.
function Set-AppTheme([bool] $Light) {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
  New-Item -Force $key -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty $key AppsUseLightTheme ([int] $Light)
}

function Measure-Run([string] $Name) {
  $measures = Join-Path $Output "measures-$Name.json"
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  $env:POLYVIBE_PROOF_MEASURE = $measures
  $env:POLYVIBE_PROOF_HOLD = '5'
  # A pause after the first frame, for a screenshot of the window as it opened, before the run
  # types, scrolls and resizes.
  $env:POLYVIBE_PROOF_SETTLE = '4'
  "== $Name"
  $errorLog = Join-Path $Output "run-$Name.err.log"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output "run-$Name.log") `
    -RedirectStandardError $errorLog
  $deadline = (Get-Date).AddMinutes(1)
  while (-not $process.HasExited -and (Get-Date) -lt $deadline -and
    -not (Select-String -Path $errorLog -Pattern 'first frame' -Quiet -ErrorAction SilentlyContinue)) {
    Start-Sleep -Milliseconds 100
  }
  if (-not $process.HasExited) {
    Start-Sleep -Milliseconds 1500
    Save-Screenshot (Join-Path $Output "screenshot-$Name-start.png")
  }
  $deadline = (Get-Date).AddMinutes(4)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  if (Test-Path $measures) {
    Start-Sleep -Seconds 1
    Save-Screenshot (Join-Path $Output "screenshot-$Name.png")
  } else {
    # What the screen shows instead: an error dialog, a window still laying out, or nothing.
    "No measures; the screen as it is:"
    Save-Screenshot (Join-Path $Output "screenshot-$Name-no-measures.png")
    $script:failed = $true
  }
  if (-not $process.WaitForExit(60000)) {
    "Still running a minute after its measures: stopped."
    Stop-Process -Id $process.Id -Force
    $script:failed = $true
  } elseif ($process.ExitCode -ne 0) {
    "Exit code: 0x{0:X8}" -f $process.ExitCode
    $script:failed = $true
  }
  Get-Content (Join-Path $Output "run-$Name.log"), (Join-Path $Output "run-$Name.err.log") -Tail 40 -ErrorAction SilentlyContinue
  if (Test-Path $measures) { Get-Content $measures }
}

# What a screen reader does first: a UI Automation client walks the window's tree of elements
# (moreSwift/swift-cross-ui#787 crashes the application there). Not Narrator itself, which a runner
# cannot drive; the walk is the same request. It says how many elements the client saw, and whether
# the application was still alive afterwards.
function Invoke-AutomationWalk {
  Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
  $measures = Join-Path $Output 'measures-windows-automation.json'
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  $env:POLYVIBE_PROOF_MEASURE = $measures
  $env:POLYVIBE_PROOF_HOLD = '20'
  "== windows-automation"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output 'run-windows-automation.log') `
    -RedirectStandardError (Join-Path $Output 'run-windows-automation.err.log')
  $deadline = (Get-Date).AddMinutes(4)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  $result = [ordered]@{ windowFound = $false; elements = 0; walkError = $null; aliveAfterWalk = $false }
  if (-not $process.HasExited) {
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $condition = New-Object System.Windows.Automation.PropertyCondition(
      [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)
    $window = $root.FindFirst([System.Windows.Automation.TreeScope]::Children, $condition)
    if ($window) {
      $result.windowFound = $true
      try {
        $all = $window.FindAll([System.Windows.Automation.TreeScope]::Descendants,
          [System.Windows.Automation.Condition]::TrueCondition)
        $result.elements = $all.Count
        $names = @($all | Select-Object -First 25 | ForEach-Object {
          "$($_.Current.ControlType.ProgrammaticName) '$($_.Current.Name)'" })
        $result.firstElements = $names
      } catch {
        $result.walkError = $_.Exception.Message
      }
    }
    Start-Sleep -Seconds 5
    $result.aliveAfterWalk = -not $process.HasExited
  }
  # A window gone with an error, not one that quit by itself at the end of its hold.
  $crashed = $false
  if ($process.HasExited) {
    $result.exitCode = '0x{0:X8}' -f $process.ExitCode
    $crashed = $process.ExitCode -ne 0
  } else {
    Stop-Process -Id $process.Id -Force
  }
  $result | ConvertTo-Json | Set-Content (Join-Path $Output 'automation-walk.json')
  $result | ConvertTo-Json
  if ($crashed) {
    "::warning title=UI Automation (#787)::The window did not survive a UI Automation walk, as Narrator would make (exit $($result.exitCode))."
  }
}

Set-AppTheme $true
Measure-Run 'windows-light'
Set-AppTheme $false
Measure-Run 'windows-dark'
Set-AppTheme $true
# The same window laying all 1,000 messages out, unpaged, as the first proof did: what paging
# saves, the state kept as low as in the paged window.
$env:POLYVIBE_PROOF_PAGE_SIZE = 'all'
Measure-Run 'windows-all-messages'
Remove-Item Env:POLYVIBE_PROOF_PAGE_SIZE
# Paged, with the sidebar's and the conversation's layouts laid out again at every update, as
# before LayoutMemo: what keeping them saves at each resize, on the same machine.
$env:POLYVIBE_PROOF_LAYOUT_MEMO = 'off'
Measure-Run 'windows-layouts-not-kept'
Remove-Item Env:POLYVIBE_PROOF_LAYOUT_MEMO
Invoke-AutomationWalk

if ($script:failed) { exit 1 }
