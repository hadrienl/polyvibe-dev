# The terminal of the interface proof on Windows (#503): the window opens its Terminal panel,
# Windows PowerShell runs in it on a pseudo console, and the panel is screenshotted, light and dark.
# Git's vim is shown; keys are typed into the window as a person types them, Tab completion
# included; a hundred mebibytes are read through it while the window's longest pause is measured.
# Each run writes the screen's text with its measures; the checks fail the step.
#
# Usage: interface-proof-windows-terminal.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, UIAutomationClient, UIAutomationTypes
Add-Type -Namespace Proof -Name Mouse -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
[DllImport("user32.dll")] public static extern void mouse_event(uint flags, uint x, uint y, uint data, System.UIntPtr extra);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$script:failed = $false

$scripts = $PSScriptRoot
$bash = 'C:\Program Files\Git\bin\bash.exe'
$vim = 'C:\Program Files\Git\usr\bin\vim.exe'
$python = (Get-Command python).Source
$screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
"Screen: $($screen.Width) x $($screen.Height)"

# The marker the input prints, computed, so that its echo does not count.
$end = "echo ('POLYVIBE-END-' + 'OK')"

function Save-Screenshot([string] $Path) {
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

function Set-AppTheme([bool] $Light) {
  $key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
  New-Item -Force $key -ErrorAction SilentlyContinue | Out-Null
  Set-ItemProperty $key AppsUseLightTheme ([int] $Light)
}

# Runs the window with its terminal, `ShellInput` typed into the shell; `Keys`, if any, typed into
# the window once the terminal shows, as SendKeys spells them. Says whether it wrote its measures;
# everything else goes to the log.
function Invoke-Run([string] $Name, [string] $ShellInput, [int] $Wait, [string[]] $Keys = @()) {
  $measures = Join-Path $Output "$Name.json"
  Remove-Item -Force $measures -ErrorAction SilentlyContinue
  Write-Host "== $Name"
  $env:POLYVIBE_PROOF_TERMINAL = '1'
  $env:POLYVIBE_PROOF_TERMINAL_MEASURE = $measures
  $env:POLYVIBE_PROOF_TERMINAL_WAIT = "$Wait"
  if ($ShellInput) { $env:POLYVIBE_PROOF_TERMINAL_INPUT = "$ShellInput`r" }
  else { Remove-Item Env:POLYVIBE_PROOF_TERMINAL_INPUT -ErrorAction SilentlyContinue }
  $log = Join-Path $Output "$Name.log"
  $errorLog = Join-Path $Output "$Name.err.log"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput $log -RedirectStandardError $errorLog
  if ($Keys.Count -gt 0) {
    $deadline = (Get-Date).AddMinutes(2)
    while (-not $process.HasExited -and (Get-Date) -lt $deadline -and
      -not (Select-String -Path $errorLog -Pattern 'terminal: shown' -Quiet -ErrorAction SilentlyContinue)) {
      Start-Sleep -Milliseconds 100
    }
    # The shell's first prompt, then the window in front and a click in the terminal, as a
    # person gives it the keyboard; found by the identifier it gives UI Automation.
    Start-Sleep -Seconds 5
    $shell = New-Object -ComObject WScript.Shell
    $null = $shell.AppActivate($process.Id)
    Start-Sleep -Milliseconds 500
    $root = [System.Windows.Automation.AutomationElement]::RootElement
    $window = $root.FindFirst([System.Windows.Automation.TreeScope]::Children,
      (New-Object System.Windows.Automation.PropertyCondition(
        [System.Windows.Automation.AutomationElement]::ProcessIdProperty, $process.Id)))
    $terminal = $null
    if ($window) {
      $terminal = $window.FindFirst([System.Windows.Automation.TreeScope]::Descendants,
        (New-Object System.Windows.Automation.PropertyCondition(
          [System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'PolyvibeTerminal')))
    }
    if ($terminal) {
      $bounds = $terminal.Current.BoundingRectangle
      Write-Host "Terminal found by UI Automation at $bounds"
      [Proof.Mouse]::SetCursorPos([int]($bounds.X + $bounds.Width / 2), [int]($bounds.Y + $bounds.Height / 2)) | Out-Null
      [Proof.Mouse]::mouse_event(0x2, 0, 0, 0, [System.UIntPtr]::Zero)  # left down
      [Proof.Mouse]::mouse_event(0x4, 0, 0, 0, [System.UIntPtr]::Zero)  # left up
      Start-Sleep -Milliseconds 500
    } else {
      Write-Host "::error title=Terminal (#503)::${Name}: no terminal for UI Automation."
      $script:failed = $true
    }
    foreach ($line in $Keys) {
      [System.Windows.Forms.SendKeys]::SendWait($line)
      Start-Sleep -Seconds 2
    }
  }
  $deadline = (Get-Date).AddSeconds($Wait + 120)
  while (-not (Test-Path $measures) -and -not $process.HasExited -and (Get-Date) -lt $deadline) {
    Start-Sleep -Milliseconds 100
  }
  Start-Sleep -Seconds 1
  Save-Screenshot (Join-Path $Output "$Name.png")
  if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force }
  Get-Content $log, $errorLog -Tail 20 -ErrorAction SilentlyContinue | Out-Host
  if (-not (Test-Path $measures)) {
    Write-Host "::error title=Terminal (#503)::$Name wrote no measures."
    $script:failed = $true
    return $false
  }
  return $true
}

# Checks a run's measures: script blocks over `$m`, the measures, and `$screen`, its text.
function Test-Run([string] $Name, [scriptblock[]] $Checks) {
  $m = Get-Content -Raw (Join-Path $Output "$Name.json") | ConvertFrom-Json
  $screen = $m.screen -join "`n"
  $m | Select-Object * -ExcludeProperty screen | ConvertTo-Json -Compress
  foreach ($check in $Checks) {
    if (-not (& $check)) {
      "::error title=Terminal (#503)::${Name}: $check"
      $script:failed = $true
    }
  }
}

$sampleChecks = @(
  { $m.reason -eq 'marker' },
  { $screen.Contains('|abcd|efgh|ijkl|') },
  { $screen.Contains([regex]::Unescape('|\u6f22\u5b57|\u304b\u306a|\ud55c\uae00|')) },
  { $screen.Contains('POLYVIBE-END-OK') }
)
$sample = "cls; & '$bash' '$(($scripts -replace '\\', '/'))/terminal-sample.sh'; $end"

Set-AppTheme $true
if (Invoke-Run 'windows-light' $sample 60) {
  Test-Run 'windows-light' ($sampleChecks + { $m.background -eq '#ffffff' })
}
Set-AppTheme $false
if (Invoke-Run 'windows-dark' $sample 60) {
  Test-Run 'windows-dark' ($sampleChecks + { $m.background -eq '#1e1e1e' })
}
Set-AppTheme $true

# vim has no end to wait for: its screen is taken after a few seconds. From the script's folder,
# the file's name short: a message wider than the screen makes vim ask for Enter.
$vimInput = "cd '$scripts'; & '$vim' -u NONE -c 'syntax on' interface-proof-linux-terminal.sh"
if (Invoke-Run 'windows-vim' $vimInput 8) {
  Test-Run 'windows-vim' @(
    { $screen.Contains('#!/usr/bin/env bash') },
    { $screen.Contains('set -u') }
  )
}

# Keys typed into the window: Tab completes a command, which must not move the focus away, then
# a computed line and the marker. SendKeys spells ( ) as {(} {)}.
$keys = @(
  'Get-Dat{TAB}{ENTER}',
  'echo typed-${(}6*7{)}; echo ${(}''POLYVIBE-END-'' {+} ''OK''{)}{ENTER}'
)
if (Invoke-Run 'windows-keys' '' 30 $keys) {
  Test-Run 'windows-keys' @(
    { $m.reason -eq 'marker' },
    { $screen.Contains('Get-Date') },
    { $screen.Contains('typed-42') }
  )
}

# A hundred mebibytes written to a file by cmd, whose redirection keeps the bytes as they are,
# then read through the terminal.
$flood = Join-Path $scripts 'terminal-flood.py'
$floodInput = "cmd /c `"$python $flood 104857600 > %TEMP%\flood.txt`"; cls; " +
  "cmd /c type %TEMP%\flood.txt; $end"
if (Invoke-Run 'windows-flood' $floodInput 900) {
  Test-Run 'windows-flood' @(
    { $m.reason -eq 'marker' },
    { $m.floodBytes + $m.droppedBytes -gt 0 },
    { $m.longestMainLoopGapSeconds -lt 1 }
  )
}

if ($script:failed) { exit 1 }
