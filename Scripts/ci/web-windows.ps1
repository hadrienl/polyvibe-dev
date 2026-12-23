# The web view on Windows (#506), launched for real in the runner's desktop session: tabs, back and
# forward, a sign-in window, the microphone and the camera asked (Chromium's made-up devices),
# cookies kept over a restart and apart for each project. Then launched as without WebView2: the
# window says what to install. Each run writes a report and is screenshotted.
#
# Usage: web-windows.ps1 -Executable <Polyvibe.exe> -Output <folder>
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -Namespace PolyvibeWeb -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr window);
[System.Runtime.InteropServices.StructLayout(System.Runtime.InteropServices.LayoutKind.Sequential)]
public struct RECT { public int Left; public int Top; public int Right; public int Bottom; }
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool GetWindowRect(System.IntPtr window, out RECT rectangle);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetWindowPos(System.IntPtr window, System.IntPtr after, int x, int y, int width, int height, uint flags);
'@
New-Item -ItemType Directory -Force $Output | Out-Null
$python = (Get-Command python -ErrorAction Stop).Source
# Windows' own folders only on its PATH, as on a machine without Swift.
$env:Path = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\WindowsPowerShell\v1.0"
$script:failed = $false

$data = Join-Path $env:RUNNER_TEMP 'polyvibe-web-data'
New-Item -ItemType Directory -Force $data | Out-Null
$fixture = Join-Path $PSScriptRoot '..\..\Packages\VibeManagerKit\Tests\VibePersistenceTests\Fixtures\mac-sessions.json'
# Redirected by the process itself, as bytes: PowerShell's pipes would re-encode the text.
$unarchive = Start-Process $python -NoNewWindow -Wait -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'shell-unarchive.py') + '"') `
  -RedirectStandardInput $fixture -RedirectStandardOutput (Join-Path $data 'sessions.json')
if ($unarchive.ExitCode -ne 0) { throw "shell-unarchive.py failed ($($unarchive.ExitCode))" }

$env:VIBE_DATA_DIRECTORY = $data
$env:VIBE_TERMINAL_HOST = 'off'
$env:POLYVIBE_WEB_MOCK_DEVICES = '1'
$env:POLYVIBE_WEB_PROOF = 'http://127.0.0.1:8506'
$pages = Start-Process $python -NoNewWindow -PassThru `
  -ArgumentList ('"' + (Join-Path $PSScriptRoot 'web-pages.py') + '" 8506 8507') `
  -RedirectStandardError (Join-Path $Output 'pages.log')

function Save-Screenshot([string] $Path) {
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bitmap = New-Object System.Drawing.Bitmap $screen.Width, $screen.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  $graphics.CopyFromScreen($screen.Location, [System.Drawing.Point]::Empty, $screen.Size)
  $bitmap.Save($Path, [System.Drawing.Imaging.ImageFormat]::Png)
  $graphics.Dispose()
  $bitmap.Dispose()
}

# The window goes past the runner's screen: its right side, where the page is, is brought on it.
function Show-Page([System.Diagnostics.Process] $Process) {
  $Process.Refresh()
  if ($Process.HasExited -or $Process.MainWindowHandle -eq [System.IntPtr]::Zero) { return }
  $rectangle = New-Object PolyvibeWeb.Native+RECT
  if (-not [PolyvibeWeb.Native]::GetWindowRect($Process.MainWindowHandle, [ref] $rectangle)) { return }
  $screen = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds.Width
  if ($rectangle.Right -le $screen) { return }
  $left = $screen - ($rectangle.Right - $rectangle.Left)
  # SWP_NOSIZE, SWP_NOZORDER and SWP_NOACTIVATE: only its place changes.
  [PolyvibeWeb.Native]::SetWindowPos($Process.MainWindowHandle, [System.IntPtr]::Zero, $left, 0, 0, 0, 0x15) | Out-Null
  Start-Sleep -Milliseconds 500
}

function Set-Width([System.Diagnostics.Process] $Process, [int] $Width) {
  $Process.Refresh()
  # SWP_NOMOVE, SWP_NOZORDER, SWP_NOACTIVATE, and SWP_NOSENDCHANGING: without it, Windows keeps the
  # window to about the size of the screen, which is narrow here.
  [PolyvibeWeb.Native]::SetWindowPos($Process.MainWindowHandle, [System.IntPtr]::Zero, 0, 0, $Width, 720, 0x416) | Out-Null
}

function Read-Report([string] $Path) {
  try { Get-Content -Raw -Encoding utf8 $Path -ErrorAction Stop | ConvertFrom-Json } catch { $null }
}

function Invoke-Web([string] $Name) {
  $report = Join-Path $Output "report-$Name.json"
  $env:POLYVIBE_WEB_REPORT = $report
  Write-Host "== $Name"
  $process = Start-Process -FilePath $Executable -PassThru `
    -RedirectStandardOutput (Join-Path $Output "run-$Name.log") `
    -RedirectStandardError (Join-Path $Output "run-$Name.err.log")
  $deadline = (Get-Date).AddMinutes(3)
  $seen = ''
  while (-not $process.HasExited -and (Get-Date) -lt $deadline) {
    $content = Read-Report $report
    if ($content.waiting -eq 'return') {
      $process.Refresh()
      [PolyvibeWeb.Native]::SetForegroundWindow($process.MainWindowHandle) | Out-Null
      [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
      Start-Sleep -Seconds 1
    }
    # Asked again until it is done, as on Linux.
    if ($content.waiting -eq 'narrow') { Set-Width $process 1000 }
    if ($content.waiting -eq 'wide') { Set-Width $process 1500 }
    if ($content.waiting -and $content.waiting -ne $seen) {
      $seen = $content.waiting
      Start-Sleep -Milliseconds 500
      Show-Page $process
      Save-Screenshot (Join-Path $Output "$Name-$seen.png")
    }
    if ($content.done) { break }
    Start-Sleep -Milliseconds 100
  }
  Show-Page $process
  Save-Screenshot (Join-Path $Output "$Name-end.png")
  if ($process.HasExited) {
    Write-Host "Polyvibe ended early ($($process.ExitCode))."
    $script:failed = $true
  } else {
    $process.Refresh()
    $process.CloseMainWindow() | Out-Null
    if (-not $process.WaitForExit(20000)) {
      Write-Host 'Stopped by force.'
      Stop-Process -Id $process.Id -Force
      $script:failed = $true
    }
  }
  Get-Content (Join-Path $Output "run-$Name.log"), (Join-Path $Output "run-$Name.err.log") -Tail 30 -ErrorAction SilentlyContinue | Out-Host
  Get-Content $report -Encoding utf8 -ErrorAction SilentlyContinue | Out-Host
}

try {
  Invoke-Web 'first'
  Invoke-Web 'second'
  $env:PYTHONUTF8 = '1'
  Push-Location $Output
  & $python (Join-Path $PSScriptRoot 'web-check.py')
  if ($LASTEXITCODE -ne 0) { $script:failed = $true }
  Pop-Location
  $env:POLYVIBE_WEB_MISSING = '1'
  Invoke-Web 'missing'
  if ((Read-Report (Join-Path $Output 'report-missing.json')).missing -like '*WebView2*') {
    'OK: without WebView2, it says so'
  } else {
    'FAILED: without WebView2, it says so'
    $script:failed = $true
  }
  Remove-Item Env:POLYVIBE_WEB_MISSING

  # The agents' tools (#507): a stand-in for Claude Code, as npm installs it, in a session of its
  # own. The other site is this computer under a name that is not its own.
  $agent = Join-Path $Output 'agent'
  New-Item -ItemType Directory -Force (Join-Path $agent 'project'), (Join-Path $agent 'bin') | Out-Null
  $away = 'http://web.polyvibe.test:8506'
  $hosts = Join-Path $env:SystemRoot 'System32\drivers\etc\hosts'
  if (-not (Select-String -Quiet 'web.polyvibe.test' $hosts)) {
    Add-Content $hosts "`r`n127.0.0.1 web.polyvibe.test"
  }
  $line = '@"{0}" "{1}" "{2}" http://127.0.0.1:8506 {3} %*' -f $python, (Join-Path $PSScriptRoot 'web-agent.py'), $agent, $away
  Set-Content -Encoding ascii (Join-Path $agent 'bin\claude.cmd') $line
  $env:Path = (Join-Path $agent 'bin') + ';' + $env:Path
  $env:CLAUDE_CONFIG_DIR = Join-Path $data 'claude-home'
  $env:POLYVIBE_WEB_AGENT = $agent
  Invoke-Web 'agent'
  & $python (Join-Path $PSScriptRoot 'web-agent-check.py') (Join-Path $Output 'report-agent.json') $agent $away
  if ($LASTEXITCODE -ne 0) { $script:failed = $true }
} finally {
  Stop-Process -Id $pages.Id -Force -ErrorAction SilentlyContinue
}
if ($script:failed) { exit 1 }
