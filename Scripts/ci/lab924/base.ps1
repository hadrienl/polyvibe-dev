# Lab #924: what a step of a resize and the first opening of a session take, then where the time goes.
param([string] $Executable, [string] $Symbols, [string] $Output, [int] $Count = 10)
$ErrorActionPreference = 'Stop'; $PSNativeCommandUseErrorActionPreference = $false; $t = $env:RUNNER_TEMP
New-Item -ItemType Directory -Force $Output | Out-Null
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
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr w, uint m, IntPtr a, IntPtr b, uint f, uint t, out IntPtr r);
  static Thread watcher; static volatile bool watching; public static System.Collections.Generic.List<double> Pauses;
  public static void Watch(IntPtr w) { Pauses = new System.Collections.Generic.List<double>(); watching = true; watcher = new Thread(() => { while (watching) { IntPtr r; Stopwatch c = Stopwatch.StartNew(); SendMessageTimeout(w, 0, IntPtr.Zero, IntPtr.Zero, 0, 20000, out r); Pauses.Add(c.Elapsed.TotalMilliseconds); Thread.Sleep(5); } }); watcher.Start(); }
  public static void Unwatch() { watching = false; watcher.Join(); }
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
[void][G]::SetProcessDPIAware(); Set-DisplayResolution -Width 1920 -Height 1080 -Force -ErrorAction SilentlyContinue | Out-Null
$bin = New-Item -ItemType Directory -Force "$t\s\bin"; $env:LAB_PYTHON = (Get-Command python).Source
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\codex.exe" "$PSScriptRoot\..\lab905\codex.cs" | Out-Null
Copy-Item "$PSScriptRoot\..\lab905\fake_codex.py" $bin; $env:PATH = "$bin;$env:PATH"
$rows = New-Object Collections.Generic.List[string]; $marks = New-Object Collections.Generic.List[string]; $turn = 0
# One size after the other, each once the last is handled, as Windows does while an edge is dragged.
function Steps([int] $Times) {
  [void][G]::ShowWindow($main, 9); Start-Sleep -Milliseconds 700; $c = New-Object Diagnostics.Stopwatch
  $all = foreach ($n in 1..$Times) { foreach ($i in 1..24) { $c.Restart(); [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 1100 + 25 * [Math]::Abs(12 - $i), 700 + 10 * [Math]::Abs(12 - $i), 0x14); $c.Elapsed.TotalMilliseconds; Start-Sleep -Milliseconds 15 } }
  [void][G]::ShowWindow($main, 3); Start-Sleep 1; [void][G]::SetForegroundWindow($main); Start-Sleep -Milliseconds 300; $all
}
function Save([string] $Name) { $b = New-Object Drawing.Bitmap 1920, 1080; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$Output\$Name.png"); $g.Dispose(); $b.Dispose() }
foreach ($which in 'warm', 'pixels', 'pauses', 'pixels', 'pauses', 'sampled') {
  $turn++; $root = "$t\s\$turn"; $null = New-Item -ItemType Directory -Force "$root\work"
  python "$PSScriptRoot\sessions924.py" "$root\data" "$root\codex" $bin "$root\work" $Count
  $env:CODEX_HOME = "$root\codex"; $env:VIBE_DATA_DIRECTORY = "$root\data"
  $app = Start-Process $Executable -PassThru; while ($app.MainWindowHandle -eq 0) { Start-Sleep -Milliseconds 100; $app.Refresh() }
  $main = $app.MainWindowHandle; Start-Sleep 6; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2; [void][G]::SetCursorPos(960, 1020)
  if ($which -eq 'sampled') {
    $first = ($app.Threads | Sort-Object StartTime | Select-Object -First 1).Id
    $sampler = Start-Process "$tool\sampler.exe" -PassThru -NoNewWindow -RedirectStandardOutput "$Output\sampler.log" -ArgumentList $app.Id, $first, "$Output\samples-10.bin", "$Output\names-10.txt", "$root\stop", "`"$Symbols;srv*$t\cache*https://msdl.microsoft.com/download/symbols`""; Start-Sleep 2
  }
  # The sessions never shown since the launch, then the same ones again.
  foreach ($round in 'first', 'again', 'again2') {
    $a = [G]::Now()
    foreach ($k in 2..9) {
      if ($which -eq 'pauses') {
        $app.Refresh(); $cpu = $app.TotalProcessorTime.TotalMilliseconds; [G]::Watch($main); Start-Sleep -Milliseconds 30; [G]::Keys(0x11, 0x30 + $k); Start-Sleep -Milliseconds 1200; [G]::Unwatch(); $app.Refresh()
        $long = @([G]::Pauses | Where-Object { $_ -gt 16 }); $rows.Add("$which`t$turn`t$round`t$k`t$([int]($long | Measure-Object -Maximum).Maximum)`t$([int]($long | Measure-Object -Sum).Sum)`t$([int]($app.TotalProcessorTime.TotalMilliseconds - $cpu))")
      } elseif ($which -eq 'sampled') { [G]::Keys(0x11, 0x30 + $k); Start-Sleep -Milliseconds 1200 }
      else { $r = [G]::Look({ [G]::Keys(0x11, 0x30 + $k) }, 300, 50, 1400, 900, 1200); $rows.Add("$which`t$turn`t$round`t$k`t$([int]$r[0])`t$([int]$r[1])") }
    }
    $marks.Add(("{0:R}`t{1:R}`t{2}`t0`t0`t0`t0`t0" -f $a, [G]::Now(), $round))
    if ($turn -eq 1) { Save "sessions-$round" }
  }
  $a = [G]::Now(); $steps = Steps $(if ($which -eq 'sampled') { 8 } else { 3 }); $marks.Add(("{0:R}`t{1:R}`tresize`t0`t0`t0`t0`t0" -f $a, [G]::Now()))
  $rows.Add("resize`t$turn`t$which`t$(($steps | ForEach-Object { [int]$_ }) -join ',')")
  if ($which -ne 'sampled') { $marks.Clear() } else {
    Set-Content "$root\stop" x; $marks | Set-Content "$Output\marks-10.tsv"; if (-not $sampler.WaitForExit(280000)) { 'sampler too long'; $sampler.Kill() }; Get-Content "$Output\sampler.log"
  }
  if ($app.HasExited) { "$which ENDED BY ITSELF" }
  $rows | Set-Content "$Output\base.tsv"; Stop-Process -Id $app.Id -Force -ErrorAction SilentlyContinue; Get-Process Polyvibe*, codex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2
}
$rows; exit 0
