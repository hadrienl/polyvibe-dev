# The time a letter takes to show in the composer (#890): real keys, timed to their pixels, in a
# session just created whose conversation is empty, then in a long one, with a short text and a long
# one, the agent at rest then writing. Notepad first, by the same means: what the machine itself takes.
# With -LimitMilliseconds, fails over it.
param(
  [Parameter(Mandatory)] [string] $Executable,
  [Parameter(Mandatory)] [string] $Output,
  [int] $LimitMilliseconds = 0,
  # The lengths of the conversations.
  [int[]] $Exchanges = @(0, 300)
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms, System.Drawing, Microsoft.VisualBasic
# Compiled: a loop of PowerShell takes milliseconds by itself. C# 5, Windows PowerShell's.
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
public static class PolyvibeLatency {
  [DllImport("user32.dll")] static extern void keybd_event(byte key, byte scan, uint flags, UIntPtr extra);
  [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint code, uint type);
  [DllImport("user32.dll")] public static extern bool SetCaretBlinkTime(uint milliseconds);
  [DllImport("user32.dll")] public static extern uint GetCaretBlinkTime();
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr window, out Edges value);
  [StructLayout(LayoutKind.Sequential)] public struct Edges { public int Left, Top, Right, Bottom; }

  static int[] Pixels(Rectangle area) {
    using (Bitmap bitmap = new Bitmap(area.Width, area.Height, PixelFormat.Format32bppRgb)) {
      using (Graphics graphics = Graphics.FromImage(bitmap)) {
        graphics.CopyFromScreen(area.Location, Point.Empty, area.Size);
      }
      BitmapData data = bitmap.LockBits(new Rectangle(Point.Empty, area.Size),
        ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
      int[] values = new int[area.Width * area.Height];
      Marshal.Copy(data.Scan0, values, 0, values.Length);
      bitmap.UnlockBits(data);
      return values;
    }
  }
  static bool Same(int[] one, int[] other) {
    for (int index = 0; index < one.Length; index++) if (one[index] != other[index]) return false;
    return true;
  }
  public static void Press(char letter) {
    byte key = (byte)char.ToUpperInvariant(letter);
    byte scan = (byte)MapVirtualKeyW(key, 0);
    keybd_event(key, scan, 0, UIntPtr.Zero);
    keybd_event(key, scan, 2, UIntPtr.Zero);
  }
  // Where a letter shows: what changes in the window when one is typed after another, the first
  // having enabled the button that sends. The lowest rows changed: a conversation that moves is above.
  public static Rectangle LineTyped(bool lowerHalf) {
    Edges edges;
    GetWindowRect(GetForegroundWindow(), out edges);
    int top = lowerHalf ? (edges.Top + edges.Bottom) / 2 : edges.Top;
    Rectangle area = Rectangle.FromLTRB(Math.Max(0, edges.Left), Math.Max(0, top), edges.Right, edges.Bottom);
    int[] before = null;
    foreach (char letter in "ab") {
      before = Pixels(area);
      Press(letter);
      Thread.Sleep(1500);
    }
    int[] after = Pixels(area);
    int bottom = -1, first = -1, left = area.Width;
    for (int row = area.Height - 1; row >= 0; row--) {
      bool changed = false;
      for (int column = 0; column < area.Width; column++) {
        if (before[row * area.Width + column] == after[row * area.Width + column]) continue;
        changed = true;
        if (column < left) left = column;
      }
      if (changed) { if (bottom < 0) bottom = row; first = row; }
      else if (bottom >= 0 && first - row > 2) break;
    }
    if (bottom < 0) throw new Exception("FAILED: a letter typed changes nothing on the screen");
    return Rectangle.FromLTRB(area.Left + left, area.Top + first, area.Right - 20, area.Top + bottom + 1);
  }
  // Milliseconds until each letter is seen; -1 after five seconds.
  public static double[] Type(string letters, Rectangle area, int pause) {
    List<double> taken = new List<double>();
    foreach (char letter in letters) {
      int[] before = Pixels(area);
      Stopwatch watch = Stopwatch.StartNew();
      Press(letter);
      double time = -1;
      while (watch.ElapsedMilliseconds < 5000) {
        if (!Same(Pixels(area), before)) { time = watch.Elapsed.TotalMilliseconds; break; }
      }
      taken.Add(time);
      if (pause > 0) Thread.Sleep(pause);
    }
    return taken.ToArray();
  }
}
'@
[PolyvibeLatency]::SetProcessDPIAware() | Out-Null
New-Item -ItemType Directory -Force $Output | Out-Null
$Output = (Resolve-Path $Output).Path
$work = Join-Path $env:RUNNER_TEMP ("latency-" + [guid]::NewGuid())
$project = Join-Path $work 'project'
New-Item -ItemType Directory $project | Out-Null
$python = (Get-Command python -ErrorAction Stop).Source
$conversation = Join-Path $PSScriptRoot 'latency_conversation.py'
$letters = 'thequickbrownfoxjump'
$runs = @()
$process = $null
$writer = $null
$notepad = $null
$reportPath = $null
# Where the text shows, found once in each window, the conversation at rest.
$area = $null
# A caret that blinks would pass for a letter. Put back at the end.
$blink = [PolyvibeLatency]::GetCaretBlinkTime()
[PolyvibeLatency]::SetCaretBlinkTime([uint32]::MaxValue) | Out-Null

function Save-Screen([string] $Name) {
  $bounds = [System.Windows.Forms.SystemInformation]::VirtualScreen
  $bitmap = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $graphics = [System.Drawing.Graphics]::FromImage($bitmap)
  try {
    $graphics.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
    $bitmap.Save((Join-Path $Output "latency-$Name.png"))
  } finally { $graphics.Dispose(); $bitmap.Dispose() }
}
function Expect([string] $What, [scriptblock] $Condition, [int] $Seconds = 60) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $deadline) {
    if ($process.HasExited) { throw "FAILED: the application ended, exit code $($process.ExitCode) ($What)" }
    try {
      $r = Get-Content $reportPath -Raw -Encoding UTF8 | ConvertFrom-Json
      if (& $Condition $r) { return }
    } catch { $null = $_ <# Read while it is being replaced: read again. #> }
    Start-Sleep -Milliseconds 200
  }
  Save-Screen 'failed'
  throw "FAILED: $What"
}
function Ask([string] $Line) {
  [System.IO.File]::WriteAllText("$reportPath.part", $Line)
  Move-Item -Force "$reportPath.part" "$reportPath.command"
}
function Send([string] $Keys) { [System.Windows.Forms.SendKeys]::SendWait($Keys) }
function Get-Used($Of) { $Of.Refresh(); $Of.TotalProcessorTime.TotalMilliseconds }
function Measure-Keys([string] $Name, [string] $File, $Of, [bool] $Control) {
  if (-not $script:area) {
    $line = [PolyvibeLatency]::LineTyped(-not $Control)
    # The whole field: a line added, or a long text, shows its letters elsewhere. Not its scroll bar.
    # From before the line's start: it was found by its second letter, and the first of a new line is
    # on its left.
    $left = [Math]::Max(0, $line.X - 14)
    $script:area = New-Object System.Drawing.Rectangle $left, ($line.Y - 4), ($line.Right - 40 - $left), ($line.Height + 40)
  }
  $area = $script:area
  Write-Host "${Name}: letters seen in $area"
  $before = Get-Used $Of
  Start-Sleep -Seconds 2
  $rest = ((Get-Used $Of) - $before) / 2000
  $before = Get-Used $Of
  $watch = [System.Diagnostics.Stopwatch]::StartNew()
  $alone = [PolyvibeLatency]::Type($letters, $area, 300)
  Start-Sleep -Seconds 1
  $row = [PolyvibeLatency]::Type($letters, $area, 0)
  Start-Sleep -Seconds 1
  $used = (Get-Used $Of) - $before - $rest * $watch.ElapsedMilliseconds
  Save-Screen $File
  $script:runs += @{
    name = $Name; control = $Control
    alone = @($alone | Where-Object { $_ -ge 0 }); row = @($row | Where-Object { $_ -ge 0 })
    lost = @(@($alone) + @($row) | Where-Object { $_ -lt 0 }).Count
    cpu = $used / (2 * $letters.Length); rest = $rest
  }
  $unseen = @(0..39 | Where-Object { (@($alone) + @($row))[$_] -lt 0 })
  if ($unseen.Count) { Write-Host "${Name}: not seen in five seconds, the letters of index $unseen" }
}
function Measure-Composer([string] $Name, [string] $File) {
  Ask 'focus composer'
  Expect 'the caret is in the composer' { param($r) $r.composerFocused }
  Measure-Keys $Name $File $process $false
  # Seen late or not, none is lost: the text ends with the forty letters typed.
  Expect "$Name, every letter typed is in the text" { param($r) $r.composerText.EndsWith($letters + $letters, [StringComparison]::Ordinal) }
  Write-Host "OK: $Name, every letter typed is in the text"
}

try {
  if (Get-Command Set-DisplayResolution -ErrorAction SilentlyContinue) { Set-DisplayResolution -Width 1920 -Height 1080 -Force }
  # Not Polyvibe's measure: whatever happens to it, the rest goes on.
  try {
    $notepad = Start-Process notepad.exe -PassThru
    Start-Sleep -Seconds 4
    [Microsoft.VisualBasic.Interaction]::AppActivate($notepad.Id) | Out-Null
    Start-Sleep -Seconds 1
    Measure-Keys 'Notepad, for comparison' 'notepad' $notepad $true
  } catch { Write-Host "Notepad was not measured: $_" }
  if ($notepad -and -not $notepad.HasExited) { Stop-Process -Id $notepad.Id -Force -ErrorAction SilentlyContinue }

  $env:VIBE_TERMINAL_HOST = 'off'
  $env:VIBE_ENABLE_MOCK_AGENT = 'only'
  $env:VIBE_MOCK_BEHAVIOUR = '--hold --session-id mock-latency'
  foreach ($count in $Exchanges) {
    $area = $null
    $env:VIBE_DATA_DIRECTORY = Join-Path $work "data-$count"
    $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY = Join-Path $work "transcripts-$count"
    New-Item -ItemType Directory $env:VIBE_DATA_DIRECTORY, $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY | Out-Null
    $env:LATENCY_TRANSCRIPT = Join-Path $env:VIBE_MOCK_TRANSCRIPT_DIRECTORY 'mock-latency.jsonl'
    & $python $conversation write $count
    $reportPath = Join-Path $work "report-$count.json"
    $env:POLYVIBE_CREATION_REPORT = $reportPath
    $process = Start-Process $Executable -PassThru -RedirectStandardOutput (Join-Path $Output 'app.log') -RedirectStandardError (Join-Path $Output 'app.err.log')
    $null = $process.Handle
    Expect 'the window is there' { param($r) $r.sessions -eq 0 } 240
    Start-Sleep -Seconds 2
    [Microsoft.VisualBasic.Interaction]::AppActivate($process.Id) | Out-Null
    Expect 'Polyvibe is in front' { param($r) $r.active }
    Send '^+n'
    Expect 'the draft opens' { param($r) $r.stage -eq 'draft' -and $r.promptFocused }
    Ask "folder $project"
    Send 'Latency'
    Expect 'the session can be created' { param($r) $r.prompt -eq 'Latency' -and $r.canCreate }
    Send '{ENTER}'
    Expect 'the session is created, its agent launched' {
      param($r) $r.stage -eq 'none' -and $r.running -contains 'Latency' -and $r.composerReady }
    Start-Sleep -Seconds 4
    $name = if ($count) { "$count exchanges" } else { 'new session' }
    Measure-Composer "$name, short text" "$count-short"
    $writer = Start-Process $python -PassThru -NoNewWindow -ArgumentList "`"$conversation`"", 'follow', '0.4'
    Start-Sleep -Seconds 1
    Measure-Composer "$name, short text, agent writing" "$count-writing"
    Stop-Process -Id $writer.Id -Force
    Start-Sleep -Seconds 2
    # Under the thousand characters from which a text pasted becomes a file joined.
    Set-Clipboard ('A long request, with what was tried and what is expected of the change. ' * 12)
    Ask 'focus composer'
    Expect 'the caret is in the composer' { param($r) $r.composerFocused }
    Send '^v'
    Start-Sleep -Seconds 1
    Send '+{ENTER}'
    Start-Sleep -Seconds 2
    Measure-Composer "$name, long text" "$count-long"
    Stop-Process -Id $process.Id -Force
    $process.WaitForExit()
  }
} finally {
  [PolyvibeLatency]::SetCaretBlinkTime($blink) | Out-Null
  foreach ($started in @($writer, $notepad, $process)) {
    if ($started -and -not $started.HasExited) { Stop-Process -Id $started.Id -Force -ErrorAction SilentlyContinue }
  }
  $env:LATENCY_MEASURES = Join-Path $Output 'latency-windows.json'
  # `@()` alone gives null: PowerShell unrolls it.
  [System.IO.File]::WriteAllText($env:LATENCY_MEASURES, (ConvertTo-Json -InputObject @($runs) -Depth 4))
  Remove-Item Env:POLYVIBE_CREATION_REPORT, Env:VIBE_DATA_DIRECTORY, Env:VIBE_TERMINAL_HOST, Env:VIBE_ENABLE_MOCK_AGENT, Env:VIBE_MOCK_BEHAVIOUR, Env:VIBE_MOCK_TRANSCRIPT_DIRECTORY -ErrorAction SilentlyContinue
  Remove-Item -Recurse -Force $work -ErrorAction SilentlyContinue
}
$limit = if ($LimitMilliseconds) { '--limit', "$LimitMilliseconds" } else { @() }
& $python (Join-Path $PSScriptRoot 'latency-summary.py') @limit
if ($LASTEXITCODE -ne 0) { exit 1 }
