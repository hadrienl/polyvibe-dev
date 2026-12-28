# Lab #924: everyday gestures, with a real keyboard and mouse and no UI Automation, while the first
# thread's stack is sampled.
param([string] $Executable, [string] $Symbols, [string] $Output, [int[]] $Counts = @(1, 10, 50), [switch] $Trace)
$ErrorActionPreference = 'Stop'; $PSNativeCommandUseErrorActionPreference = $false
New-Item -ItemType Directory -Force $Output | Out-Null; $t = $env:RUNNER_TEMP
$tool = New-Item -ItemType Directory -Force "$t\tool"
$vs = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath
cmd /c "`"$vs\VC\Auxiliary\Build\vcvars64.bat`" >nul && cl /nologo /O2 /MT /D_CRT_SECURE_NO_WARNINGS /Fe:$tool\sampler.exe /Fo:$tool\ $PSScriptRoot\sampler.c"
if (-not (Test-Path "$tool\sampler.exe")) { throw 'no sampler' }
Copy-Item "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\dbghelp.dll", "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\symsrv.dll", "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\dbgcore.dll" $tool
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Diagnostics; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices; using System.Threading;
public static class G {
  [DllImport("user32.dll")] static extern void keybd_event(byte k, byte s, uint f, UIntPtr e);
  [DllImport("user32.dll")] static extern uint MapVirtualKeyW(uint c, uint t);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint x, uint y, int d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr w, IntPtr a, int x, int y, int cx, int cy, uint f);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int c);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern int GetGuiResources(IntPtr p, int k);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public static double Now() { return (double)Stopwatch.GetTimestamp() / Stopwatch.Frequency; }
  public static void Keys(params int[] keys) {
    foreach (int k in keys) keybd_event((byte)k, (byte)MapVirtualKeyW((uint)k, 0), 0, UIntPtr.Zero);
    for (int i = keys.Length - 1; i >= 0; i--) keybd_event((byte)keys[i], (byte)MapVirtualKeyW((uint)keys[i], 0), 2, UIntPtr.Zero);
  }
  public static void Wheel(int d) { mouse_event(0x800, 0, 0, d, UIntPtr.Zero); }
  public static void Click(int x, int y) { SetCursorPos(x, y); Thread.Sleep(40); mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
  static Bitmap bitmap; static int[] one, two;
  static int[] Pixels(int[] into, Rectangle a) {
    if (bitmap == null || bitmap.Size != a.Size) bitmap = new Bitmap(a.Width, a.Height, PixelFormat.Format32bppRgb);
    using (Graphics g = Graphics.FromImage(bitmap)) g.CopyFromScreen(a.Location, Point.Empty, a.Size);
    BitmapData d = bitmap.LockBits(new Rectangle(Point.Empty, a.Size), ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb);
    if (into == null || into.Length != a.Width * a.Height) into = new int[a.Width * a.Height];
    Marshal.Copy(d.Scan0, into, 0, into.Length); bitmap.UnlockBits(d); return into;
  }
  static bool Same(int[] a, int[] b) { for (int i = 0; i < a.Length; i++) if (a[i] != b[i]) return false; return true; }
  // Milliseconds until the first change seen, and until the last one, while it is looked at.
  public static double[] Look(Action act, int x, int y, int w, int h, int milliseconds) {
    Rectangle a = new Rectangle(x, y, w, h); one = Pixels(one, a); Stopwatch c = Stopwatch.StartNew(); act(); double first = -1, last = -1;
    while (c.ElapsedMilliseconds < milliseconds) {
      double at = c.Elapsed.TotalMilliseconds; two = Pixels(two, a);
      if (!Same(one, two)) { if (first < 0) first = c.Elapsed.TotalMilliseconds; last = c.Elapsed.TotalMilliseconds; int[] s = one; one = two; two = s; }
    }
    return new double[] { first, last };
  }
}
'@
[void][G]::SetProcessDPIAware()
Set-DisplayResolution -Width 1920 -Height 1080 -Force -ErrorAction SilentlyContinue | Out-Null
function Save([string] $Name) {
  $b = New-Object Drawing.Bitmap 1920, 1080; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$Output\$Name.png"); $g.Dispose(); $b.Dispose()
}
# The Settings button, in a window that fills a screen 1920 points wide.
$at = 1752, 24
foreach ($count in $Counts) {
  $root = "$t\g$count"; $bin = New-Item -ItemType Directory -Force "$root\bin"; $null = New-Item -ItemType Directory -Force "$root\work"
  & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\codex.exe" "$PSScriptRoot\..\lab905\codex.cs" | Out-Null
  Copy-Item "$PSScriptRoot\..\lab905\fake_codex.py" $bin
  python "$PSScriptRoot\sessions924.py" "$root\data" "$root\codex" $bin "$root\work" $count
  $path = $env:PATH; $env:PATH = "$bin;$path"; $env:CODEX_HOME = "$root\codex"; $env:VIBE_DATA_DIRECTORY = "$root\data"; $env:LAB_PYTHON = (Get-Command python).Source
  $marks = New-Object Collections.Generic.List[string]; $times = New-Object Collections.Generic.List[string]
  $clock = [G]::Now()
  $app = Start-Process $Executable -PassThru -RedirectStandardOutput "$Output\app-$count.log" -RedirectStandardError "$Output\app-$count.err.log"
  while ($app.MainWindowHandle -eq 0 -and -not $app.HasExited) { Start-Sleep -Milliseconds 50; $app.Refresh() }
  $main = $app.MainWindowHandle
  $times.Add("$count open - window $([int](([G]::Now() - $clock) * 1000))"); $env:PATH = $path
  Start-Sleep 6; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2
  if ($Trace) {
    # Who tells the views that a model changed: the notice is given inside the property's setter.
    $log = "$Output\notices.txt"
    Set-Content "$root\trace.cdb" @(".logopen $log", 'sxd *', 'bm /a Polyvibe!*ModelObserverPAAE7observe4with*cfU0_ ".echo NOTICE; .echotime; k 30; gc"', 'bl', 'g')
    $cdb = Start-Process "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe" -PassThru -NoNewWindow -RedirectStandardOutput "$Output\cdb.log" -ArgumentList '-p', $app.Id, '-y', "`"$Symbols`"", '-cf', "$root\trace.cdb"
    Start-Sleep 25
    foreach ($i in 1..4) { Add-Content "$Output\acts.txt" "$(Get-Date -Format HH:mm:ss.fff) switch"; [void][G]::SetForegroundWindow($main); [G]::Keys(0x11, 0x30 + $i); Start-Sleep 9 }
    foreach ($i in 5..6) { Add-Content "$Output\acts.txt" "$(Get-Date -Format HH:mm:ss.fff) launch"; [G]::Keys(0x11, 0x30 + $i); Start-Sleep 5; [G]::Keys(0x11, 0x10, 0x52); Start-Sleep 6 }
    Add-Content "$Output\acts.txt" "$(Get-Date -Format HH:mm:ss.fff) working"; Save 'traced'; Start-Sleep 25
    Stop-Process -Id $cdb.Id -Force; Get-Process Polyvibe*, codex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
    Get-Content "$Output\cdb.log" -TotalCount 60 | Select-Object -Last 25; (Select-String NOTICE $log).Count; exit 0
  }
  $first = ($app.Threads | Sort-Object StartTime | Select-Object -First 1).Id
  $sampler = Start-Process "$tool\sampler.exe" -PassThru -NoNewWindow -RedirectStandardOutput "$Output\sampler-$count.log" -ArgumentList $app.Id, $first, "$Output\samples-$count.bin", "$Output\names-$count.txt", "$root\stop", "`"$Symbols;srv*$t\cache*https://msdl.microsoft.com/download/symbols`""
  Start-Sleep 2
  $script:state = 'quiet'
  function Phase([string] $Name, [scriptblock] $Do) {
    [void][G]::SetForegroundWindow($main); $app.Refresh(); $cpu = $app.TotalProcessorTime.TotalMilliseconds; $a = [G]::Now()
    & $Do; $b = [G]::Now(); $app.Refresh()
    $marks.Add(("{0:R}`t{1:R}`t{2} {3}`t{4:N0}`t{5}`t{6}`t{7}`t{8}" -f $a, $b, $state, $Name, (($app.TotalProcessorTime.TotalMilliseconds - $cpu) / ($b - $a) / 10), $app.HandleCount, $app.Threads.Count, [G]::GetGuiResources($app.Handle, 0), [G]::GetGuiResources($app.Handle, 1)))
  }
  function Timed([string] $Name, [scriptblock] $Act, [int] $For = 900) { $r = [G]::Look($Act, 0, 0, 1900, 1000, $For); $times.Add(("{0} {1} {2} first {3:N0} last {4:N0}" -f $count, $state, $Name, $r[0], $r[1])) }
  function All-Gestures {
    Phase 'rest' { Start-Sleep 6 }
    if ($count -gt 1) { Phase 'switch' { foreach ($i in 1..4) { foreach ($k in 0x31, 0x32) { Timed 'switch' { [G]::Keys(0x11, $k) } } } } }
    Phase 'scroll-conversation' { [void][G]::SetCursorPos(900, 500); foreach ($i in 1..30) { [G]::Wheel($(if ($i -le 20) { 240 } else { -240 })); Start-Sleep -Milliseconds 60 }; Start-Sleep -Milliseconds 400 }
    Timed 'wheel' { [G]::Wheel(360) }; Timed 'wheel' { [G]::Wheel(-360) }
    if ($count -gt 10) { Phase 'scroll-sidebar' { [void][G]::SetCursorPos(130, 600); foreach ($i in 1..30) { [G]::Wheel($(if ($i -le 15) { -240 } else { 240 })); Start-Sleep -Milliseconds 60 }; Start-Sleep -Milliseconds 400 } }
    Phase 'resize' { [void][G]::ShowWindow($main, 9); foreach ($i in 0..24) { [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 1100 + 25 * [Math]::Abs(12 - $i), 700 + 10 * [Math]::Abs(12 - $i), 0x4014); Start-Sleep -Milliseconds 50 }; Start-Sleep -Milliseconds 500; [void][G]::ShowWindow($main, 3); Start-Sleep 1 }
    if ($at) { Phase 'settings' { foreach ($i in 1..3) {
      Timed 'settings' { [G]::Click($at[0], $at[1]) } 1500; if ($i -eq 1 -and $state -eq 'quiet') { Save "settings-$count" }
      if ([G]::GetForegroundWindow() -ne $main) { [G]::Keys(0x12, 0x73) }; Start-Sleep -Milliseconds 700; [void][G]::SetForegroundWindow($main) } } }
  }
  All-Gestures; Save "quiet-$count"
  $agents = [Math]::Min(3, $count)
  foreach ($i in 1..$agents) { [G]::Keys(0x11, 0x30 + $i); Start-Sleep -Milliseconds 900; [G]::Keys(0x11, 0x10, 0x52); Start-Sleep -Milliseconds 2500 }
  Start-Sleep 4; $script:state = 'working'
  $times.Add("$count agents $(@(Get-ChildItem $bin -Filter 'running-*').Count)"); Save "working-$count"
  All-Gestures
  Phase 'type' { [void][G]::SetForegroundWindow($main); [G]::Click(800, 960); Start-Sleep -Milliseconds 300; foreach ($c in 'thequickbrownfox'.ToUpper().ToCharArray()) { [G]::Keys([int]$c); Start-Sleep -Milliseconds 110 }; Start-Sleep -Milliseconds 500 }
  Save "typed-$count"
  Set-Content "$root\stop" x; $marks | Set-Content "$Output\marks-$count.tsv"; $times | Set-Content "$Output\times-$count.txt"; $times; $marks
  if (-not $sampler.WaitForExit(280000)) { 'sampler too long'; $sampler.Kill() }; Get-Content "$Output\sampler-$count.log"
  Get-Process Polyvibe*, codex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2
}
exit 0
