# Lab #924: what ends the application when the red close button is left by, once Settings is shown again.
param([string] $Executable, [string] $Symbols, [string] $Output, [string] $How = 'debugger')
$ErrorActionPreference = 'Stop'; $t = $env:RUNNER_TEMP; New-Item -ItemType Directory -Force $Output | Out-Null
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
  [StructLayout(LayoutKind.Sequential)] public struct R { public int L, T, Rr, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr w, out R r);
  [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr w);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr w);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr w, uint m, IntPtr a, string b, uint f, uint t, out IntPtr r);
  public static void Tell() { IntPtr r; SendMessageTimeout(new IntPtr(0xffff), 0x1a, IntPtr.Zero, "ImmersiveColorSet", 2, 2000, out r); }
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr w, uint m, IntPtr a, IntPtr b);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint p);
  public static int Owner(IntPtr w) { uint p; GetWindowThreadProcessId(w, out p); return (int)p; }
  delegate bool Each(IntPtr w, IntPtr p);
  [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr w, Each e, IntPtr p);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassNameW(IntPtr w, System.Text.StringBuilder s, int n);
  public static string Class(IntPtr w) { var s = new System.Text.StringBuilder(200); GetClassNameW(w, s, 200); return s.ToString(); }
  public static IntPtr[] Children(IntPtr w) { var l = new System.Collections.Generic.List<IntPtr>(); EnumChildWindows(w, (c, p) => { l.Add(c); return true; }, IntPtr.Zero); return l.ToArray(); }
  public static string Shade(int x, int y) { using (var b = new Bitmap(1, 1)) using (var g = Graphics.FromImage(b)) { g.CopyFromScreen(x, y, 0, 0, b.Size); var c = b.GetPixel(0, 0); return c.R + "," + c.G + "," + c.B; } }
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
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'; New-Item $key -Force | Out-Null
function Theme([int] $Light) { Set-ItemProperty $key AppsUseLightTheme $Light -Type DWord; [G]::Tell() }
function Open-Settings {
  [void][G]::SetForegroundWindow($main); $r = New-Object G+R; [void][G]::GetWindowRect($main, [ref]$r)
  if ([G]::IsZoomed($main)) { [G]::Click(1752, 24) } else { [G]::Click($r.Rr - 168 + 8, $r.T + 24) }
}
# The settings window in front, or zero after five seconds.
function Wait-Settings { $c = [Diagnostics.Stopwatch]::StartNew(); while ($c.ElapsedMilliseconds -lt 5000) { $w = [G]::GetForegroundWindow(); if ($w -ne $main -and $w -ne [IntPtr]::Zero -and [G]::IsWindowVisible($w)) { return $w }; Start-Sleep -Milliseconds 20 }; return [IntPtr]::Zero }
python "$PSScriptRoot\sessions924.py" "$t\p\data" "$t\p\codex" $bin "$t\p\work" 5; $env:CODEX_HOME = "$t\p\codex"
$cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
$env:VIBE_DATA_DIRECTORY = "$t\p\data"; $app = Start-Process $Executable -PassThru; $null = $app.Handle
while ($app.MainWindowHandle -eq 0) { Start-Sleep -Milliseconds 100; $app.Refresh() }
$main = $app.MainWindowHandle; Start-Sleep 5; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2
$other = Start-Process cmd.exe -PassThru -ArgumentList '/k', 'title other'; Start-Sleep 2; $other.Refresh(); $aside = $other.MainWindowHandle
"aside $aside class $([G]::Class($aside)) in front $([G]::GetForegroundWindow())"
[void][G]::SetForegroundWindow($main); Start-Sleep -Milliseconds 400; "main in front $([G]::GetForegroundWindow() -eq $main)"
$f = [G]::SetForegroundWindow($aside); Start-Sleep -Milliseconds 400; "aside asked $f, in front $([G]::GetForegroundWindow()) $([G]::Class([G]::GetForegroundWindow()))"
[void][G]::SetForegroundWindow($main); Start-Sleep 1
[G]::Keys(0x11, 0x31); Start-Sleep 1; $r = [G]::Look({ [G]::Keys(0x11, 0xBB) }, 300, 100, 1200, 800, 1500); "Ctrl+= first $([int]$r[0]) last $([int]$r[1])"
$r = [G]::Look({ [G]::Keys(0x11, 0x30) }, 300, 100, 1200, 800, 1500); "Ctrl+0 first $([int]$r[0]) last $([int]$r[1])"
function Open-It { foreach ($n in 1..3) { Open-Settings; $x = Wait-Settings; if ($x -ne [IntPtr]::Zero -and [G]::Owner($x) -eq $app.Id) { return $x } }; throw 'not opened' }
$w = Open-It; Start-Sleep 1; [void][G]::SetWindowPos($w, [IntPtr]::Zero, 420, 120, 960, 790, 0x14); Start-Sleep -Milliseconds 500
"children: $(([G]::Children($w) | ForEach-Object { "$_ $([G]::Class($_))" }) -join '; ')"
function Red([string] $Name) { Start-Sleep -Milliseconds 700; "{0,-34} {1}" -f $Name, [G]::Shade(1330, 130) }
Red 'at first'
$z = [IntPtr]::Zero
$ways = [ordered]@{
  'nothing' = { }
  'nothing, pointer moved in' = { $script:move = $true }
  'nc leave, window' = { [void][G]::PostMessageW($w, 0x2A2, $z, $z) }
  'leave, window' = { [void][G]::PostMessageW($w, 0x2A3, $z, $z) }
  'nc leave, children' = { foreach ($c in [G]::Children($w)) { [void][G]::PostMessageW($c, 0x2A2, $z, $z) } }
  'leave, children' = { foreach ($c in [G]::Children($w)) { [void][G]::PostMessageW($c, 0x2A3, $z, $z) } }
  'pointer leave, children' = { foreach ($c in [G]::Children($w)) { [void][G]::PostMessageW($c, 0x24A, $z, $z) } }
  'cancel mode' = { foreach ($c in @($w) + [G]::Children($w)) { [void][G]::PostMessageW($c, 0x1F, $z, $z) } }
  'minimised and restored' = { $script:mini = $true }
  'resized' = { $script:size = $true }
  'maximised and restored' = { $script:maxi = $true }
}
foreach ($way in $ways.Keys) {
  $script:move = $script:mini = $script:size = $script:maxi = $false
  # From a clean state: over the button, then away.
  [void][G]::SetCursorPos(1348, 143); Start-Sleep -Milliseconds 300; [void][G]::SetCursorPos(1100, 143); Start-Sleep -Milliseconds 300; [void][G]::SetCursorPos(1000, 500); Red "$way / clean"
  [G]::Click(1348, 143); Start-Sleep -Milliseconds 900; if ([G]::IsWindowVisible($w)) { "$way NOT HIDDEN"; continue }
  & $ways[$way]; Start-Sleep -Milliseconds 300
  $v = Open-It; if ($v -ne $w) { "$way ANOTHER WINDOW" }
  [void][G]::SetCursorPos(1915, 1025); Red "$way / shown"
  if ($move) { [void][G]::SetCursorPos(1000, 500); Start-Sleep -Milliseconds 200; [void][G]::SetCursorPos(1100, 300); Red "$way / then" ; [void][G]::SetCursorPos(1100, 140); Red "$way / over the title" }
  if ($mini) { [void][G]::ShowWindow($w, 6); Start-Sleep 1; [void][G]::ShowWindow($w, 9); Red "$way / then" }
  if ($size) { [void][G]::SetWindowPos($w, $z, 420, 120, 961, 790, 0x14); Start-Sleep -Milliseconds 100; [void][G]::SetWindowPos($w, $z, 420, 120, 960, 790, 0x14); Red "$way / then" }
  if ($maxi) { [void][G]::ShowWindow($w, 3); Start-Sleep 1; [void][G]::ShowWindow($w, 9); Red "$way / then" }
}
Stop-Process -Id $other.Id, $app.Id -Force
exit 0
