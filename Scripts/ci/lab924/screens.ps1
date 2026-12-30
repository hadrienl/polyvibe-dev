# Lab #924: the same steps on two versions, Settings closed and opened again and windows of many
# sizes, then their pictures compared pixel by pixel.
param([string] $Before, [string] $After, [string] $Output)
$ErrorActionPreference = 'Stop'; $t = $env:RUNNER_TEMP; New-Item -ItemType Directory -Force "$Output\before", "$Output\after" | Out-Null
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
  public static string Differ(string a, string b) {
    using (var x = new Bitmap(a)) using (var y = new Bitmap(b)) {
      int n = 0, l = 9999, u = 9999, r = 0, d = 0; Rectangle all = new Rectangle(0, 0, x.Width, x.Height); int[] p = null, q = null; p = Read(x, all); q = Read(y, all);
      for (int k = 0; k < p.Length; k++) if (p[k] != q[k]) { int i = k % x.Width, j = k / x.Width; n++; l = Math.Min(l, i); r = Math.Max(r, i); u = Math.Min(u, j); d = Math.Max(d, j); }
      return n == 0 ? "same" : n + " pixels differ, " + l + "," + u + " to " + r + "," + d;
    }
  }
  static int[] Read(Bitmap b, Rectangle a) { BitmapData d = b.LockBits(a, ImageLockMode.ReadOnly, PixelFormat.Format32bppRgb); int[] o = new int[a.Width * a.Height]; Marshal.Copy(d.Scan0, o, 0, o.Length); b.UnlockBits(d); return o; }
  [DllImport("user32.dll")] public static extern bool PostMessageW(IntPtr w, uint m, IntPtr a, IntPtr b);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint p);
  public static int Owner(IntPtr w) { uint p; GetWindowThreadProcessId(w, out p); return (int)p; }
  // Alt+F4, only ever to a window of the program looked at.
  public static bool CloseByKeys(IntPtr w, int process) { if (GetForegroundWindow() != w || Owner(w) != process) return false; Keys(0x12, 0x73); return true; }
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
function Wait-Settings { $c = [Diagnostics.Stopwatch]::StartNew(); while ($c.ElapsedMilliseconds -lt 5000) { $w = [G]::GetForegroundWindow(); if ($w -ne $main -and $w -ne [IntPtr]::Zero -and [G]::IsWindowVisible($w) -and [G]::Owner($w) -eq $app.Id) { return $w }; Start-Sleep -Milliseconds 20 }; return [IntPtr]::Zero }
python "$PSScriptRoot\sessions924.py" "$t\p\data" "$t\p\codex" $bin "$t\p\work" 5
$env:CODEX_HOME = "$t\p\codex"; $left = 0; $names = New-Object Collections.Generic.List[string]
foreach ($which in 'before', 'after') {
  $exe = if ($which -eq 'before') { $Before } else { $After }; Theme 1
  function Open($Data) {
    $env:VIBE_DATA_DIRECTORY = $Data; $script:app = Start-Process $exe -PassThru
    while ($app.MainWindowHandle -eq 0) { if ($app.HasExited) { throw 'ended' }; Start-Sleep -Milliseconds 100; $app.Refresh() }
    $script:main = $app.MainWindowHandle; Start-Sleep 6; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2
  }
  function Shut([string] $When) { $app.Refresh(); [void][G]::PostMessageW($main, 0x10, [IntPtr]::Zero, [IntPtr]::Zero); $c = [Diagnostics.Stopwatch]::StartNew(); if ($app.WaitForExit(15000)) { "$which, ${When}: ended in $($c.ElapsedMilliseconds) ms" } else { "$which, ${When}: NOT ENDED BY ITSELF"; $app.Kill() }; Start-Sleep 1 }
  function Shot([string] $Name, [int] $Wait = 1200) {
    [void][G]::SetCursorPos(1915, 1025); Start-Sleep -Milliseconds $Wait; $b = New-Object Drawing.Bitmap 1920, 1030; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$Output\$which\$Name.png"); $g.Dispose(); $b.Dispose()
    if ($which -eq 'before') { $names.Add($Name) }
  }
  # Always at the same place: a new window takes another at each opening.
  function Settings([int] $Width = 960, [int] $Height = 790) { Open-Settings; $script:w = Wait-Settings; if ($w -eq [IntPtr]::Zero) { Open-Settings; $script:w = Wait-Settings }; if ($w -eq [IntPtr]::Zero) { "$which NOT OPENED"; return }; Start-Sleep -Milliseconds 700; [void][G]::SetWindowPos($w, [IntPtr]::Zero, 420, 120, $Width, $Height, 0x14); Start-Sleep -Milliseconds 500 }
  function Page([int] $Y) { [G]::Click(420 + 95, 120 + $Y); Start-Sleep -Milliseconds 800 }
  function Leave {
    # In turn with the keyboard, the button and a message.
    $script:left++; [void][G]::SetForegroundWindow($w); Start-Sleep -Milliseconds 100
    if ($left % 3 -eq 1) { if (-not [G]::CloseByKeys($w, $app.Id)) { "$which NOT IN FRONT" } } elseif ($left % 3 -eq 2) { $r = New-Object G+R; [void][G]::GetWindowRect($w, [ref]$r); [G]::Click($r.Rr - 31, $r.T + 23) } else { [void][G]::PostMessageW($w, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }
    Start-Sleep -Milliseconds 900; if ($app.HasExited) { throw "$which ended when Settings was closed ($left)" }; if ([G]::IsWindowVisible($w)) { "$which NOT CLOSED ($left)" }; [void][G]::SetForegroundWindow($main); Start-Sleep -Milliseconds 300 }
  Copy-Item -Recurse "$t\p\data" "$t\p\data-$which"; Open "$t\p\data-$which"
  [G]::Keys(0x11, 0x33); Start-Sleep 2
  Settings; Shot 'settings'; Leave; Shot 'settings-left'; Settings; Shot 'settings-again'
  $pages = [ordered]@{ conversation = 115; badges = 151; notifications = 187; claude = 255; codex = 291; web = 395; templates = 431; coordination = 467; worktrees = 503; voice = 539; archive = 575; privacy = 611; updates = 647; general = 79 }
  foreach ($p in $pages.Keys) { Page $pages[$p]; Shot "page-$p" 700; Leave; Settings; Shot "page-$p-again" 700 }
  # Scrolled, left, and opened again.
  Page 115; [void][G]::SetCursorPos(1000, 500); foreach ($i in 1..6) { [G]::Wheel(-240); Start-Sleep -Milliseconds 80 }; Shot 'scrolled'; Leave; Settings; Shot 'scrolled-again'; Page 79
  # What changes while it is closed: the theme, the size of the text.
  Leave; Theme 0; Start-Sleep 2; Settings; Shot 'dark-again'; Page 115; Shot 'dark-conversation'; Leave
  [G]::Keys(0x11, 0x6B); [G]::Keys(0x11, 0x6B); Theme 1; Start-Sleep 2; Settings; Shot 'larger-text'; Leave; [G]::Keys(0x11, 0x30); Start-Sleep 1; Settings; Shot 'usual-text'; Page 79
  # Sizes of Settings, kept or not by the next opening: the same one is asked again.
  [void][G]::SetWindowPos($w, [IntPtr]::Zero, 420, 120, 620, 480, 0x14); Shot 'settings-small'; [void][G]::SetWindowPos($w, [IntPtr]::Zero, 420, 120, 1300, 850, 0x14); Shot 'settings-large'; Leave
  # Closed right after it was opened, then opened: nothing may be left behind.
  foreach ($i in 1..4) { Open-Settings; Start-Sleep -Milliseconds (60 * $i); $f = [G]::GetForegroundWindow(); if ($f -ne $main -and [G]::Owner($f) -eq $app.Id) { [void][G]::PostMessageW($f, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) }; Start-Sleep -Milliseconds 50 }; Start-Sleep 1
  Settings; Shot 'after-quick-turns'; Leave
  # The window itself, at many sizes, as they are reached little by little.
  [void][G]::ShowWindow($main, 9); Start-Sleep 1
  foreach ($s in @(1400, 900), @(1000, 700), @(860, 600), @(1180, 760), @(700, 500), @(1850, 1000)) {
    foreach ($i in 0..8) { [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, $s[0] + 10 * (8 - $i), $s[1] + 5 * (8 - $i), 0x4014); Start-Sleep -Milliseconds 40 }
    Shot "size-$($s[0])x$($s[1])"
  }
  [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 1200, 800, 0x14); Start-Sleep 1
  [G]::Click(20 + 34, 44); Start-Sleep 1; Shot 'folded'; [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 900, 640, 0x14); Shot 'folded-small'; [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 1200, 800, 0x14); [G]::Click(20 + 34, 44); Start-Sleep 1; Shot 'unfolded'
  [G]::Keys(0x11, 0x10, 0x4E); Start-Sleep 2; Shot 'draft'; [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 900, 640, 0x14); Shot 'draft-small'; [void][G]::ShowWindow($main, 3); Start-Sleep 1; Shot 'draft-large'
  [G]::Keys(0x11, 0x32); Start-Sleep 2; Shot 'session'
  Shut 'Settings closed'
  Open "$t\p\data-$which"; Settings; Shut 'Settings open'
  Open "$t\p\data-$which"; Shot 'relaunched'; Shut 'Settings never opened'
}
foreach ($n in $names) { "{0,-26} {1}" -f $n, [G]::Differ("$Output\before\$n.png", "$Output\after\$n.png") }
# In the new version alone: opened again, a page is what it was.
foreach ($p in $pages.Keys) { "after, again: {0,-14} {1}" -f $p, [G]::Differ("$Output\after\page-$p.png", "$Output\after\page-$p-again.png") }
exit 0
