# Lab #924: resizing, the opening of Settings, and what its hidden window costs, on two versions in
# turn on the same machine.
param([string] $Before, [string] $After, [string] $Output, [int] $Count = 10)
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
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w, out uint p);
  public static int Owner(IntPtr w) { uint p; GetWindowThreadProcessId(w, out p); return (int)p; }
  // Alt+F4, only ever to a window of the program looked at.
  public static bool CloseByKeys(IntPtr w, int process) { if (GetForegroundWindow() != w || Owner(w) != process) return false; Keys(0x12, 0x73); return true; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowW(string c, string n);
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
$rows = New-Object Collections.Generic.List[string]; $turn = 0
$other = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', '"Add-Type -AssemblyName System.Windows.Forms; $f = New-Object Windows.Forms.Form; $f.Text = \"other924\"; [Windows.Forms.Application]::Run($f)"'
$aside = [IntPtr]::Zero; foreach ($i in 1..60) { Start-Sleep -Milliseconds 250; $aside = [G]::FindWindowW([NullString]::Value, 'other924'); if ($aside -ne [IntPtr]::Zero) { break } }
if ($aside -eq [IntPtr]::Zero) { throw 'no other window' }; [void][G]::ShowWindow($aside, 5)
[void][G]::SetWindowPos($aside, [IntPtr]::Zero, 1500, 850, 300, 150, 0x14)
foreach ($which in 'warm', 'before', 'after', 'after', 'before', 'before', 'after') {
  $turn++; $root = "$t\s\$turn"; $null = New-Item -ItemType Directory -Force "$root\work"; Theme 1
  python "$PSScriptRoot\sessions924.py" "$root\data" "$root\codex" $bin "$root\work" $Count
  $env:CODEX_HOME = "$root\codex"; $env:VIBE_DATA_DIRECTORY = "$root\data"
  $app = Start-Process $(if ($which -eq 'after') { $After } else { $Before }) -PassThru
  while ($app.MainWindowHandle -eq 0) { Start-Sleep -Milliseconds 100; $app.Refresh() }
  $main = $app.MainWindowHandle; Start-Sleep 6; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2; [void][G]::SetCursorPos(960, 1020)
  # The first thread's pauses and the processor's time, while and after something is done.
  function Paced([string] $State, [string] $Name, [scriptblock] $Act, [int] $After = 1300) {
    $app.Refresh(); $cpu = $app.TotalProcessorTime.TotalMilliseconds; [G]::Watch($main); Start-Sleep -Milliseconds 30; & $Act; Start-Sleep -Milliseconds $After; [G]::Unwatch(); $app.Refresh()
    $long = @([G]::Pauses | Where-Object { $_ -gt 16 }); $rows.Add("$which`t$turn`t$State`t$Name`tpauses`t$([int]($long | Measure-Object -Maximum).Maximum)`t$([int]($long | Measure-Object -Sum).Sum)`t$([int]($app.TotalProcessorTime.TotalMilliseconds - $cpu))")
  }
  function Everyday([string] $State) {
    foreach ($i in 1..2) { Paced $State 'theme' { Theme 0 } 1800; Paced $State 'theme' { Theme 1 } 1800 }
    foreach ($i in 1..3) { Paced $State 'away-and-back' { [void][G]::SetForegroundWindow($aside); Start-Sleep -Milliseconds 400; if ([G]::GetForegroundWindow() -ne $aside) { $rows.Add("$which`t$turn`t$State`taway-and-back`tNOT AWAY") }; [void][G]::SetForegroundWindow($main) } 700 }
    foreach ($i in 1..2) { Paced $State 'text-size' { [G]::Keys(0x11, 0x6B) } 1000; Paced $State 'text-size' { [G]::Keys(0x11, 0x30) } 1000 }
    foreach ($k in 1, 2, 3, 1) { Paced $State 'switch' { [G]::Keys(0x11, 0x30 + $k) } }
    foreach ($i in 1..2) { Paced $State 'rest' { } 1500 }
  }
  function Resizes([string] $State, [int] $Times) {
    [void][G]::ShowWindow($main, 9); Start-Sleep -Milliseconds 700
    foreach ($n in 1..$Times) { Paced $State 'resize' { foreach ($i in 0..24) { [void][G]::SetWindowPos($main, [IntPtr]::Zero, 20, 20, 1100 + 25 * [Math]::Abs(12 - $i), 700 + 10 * [Math]::Abs(12 - $i), 0x4014); Start-Sleep -Milliseconds 50 } } 700 }
    [void][G]::ShowWindow($main, 3); Start-Sleep 1; [void][G]::SetForegroundWindow($main)
  }
  function Close-Settings([string] $State, [string] $Name, [IntPtr] $Window) {
    if ($Window -eq [IntPtr]::Zero) { $rows.Add("$which`t$turn`t$State`t$Name`tNOT OPENED"); return }
    if (-not [G]::CloseByKeys($Window, $app.Id)) { $rows.Add("$which`t$turn`t$State`t$Name`tNOT IN FRONT") }; Start-Sleep -Milliseconds 900; if ($app.HasExited) { throw "$which ended when Settings was closed" }
    if ([G]::IsWindowVisible($Window)) { $rows.Add("$which`t$turn`t$State`t$Name`tNOT CLOSED") }
    [void][G]::SetForegroundWindow($main); [void][G]::SetCursorPos(960, 1020); Start-Sleep -Milliseconds 500; $app.Refresh()
    $rows.Add("$which`t$turn`t$State`t$Name`tobjects`t$([G]::GetGuiResources($app.Handle, 0))`t$([G]::GetGuiResources($app.Handle, 1))`t$([int]($app.PrivateMemorySize64 / 1MB))")
  }
  function Openings([string] $State, [int] $Seen, [int] $Timed) {
    foreach ($i in 1..$Seen) { $name = if ($i -eq 1 -and $State -eq 'quiet') { 'settings-first' } else { 'settings-again' }
      $r = [G]::Look({ Open-Settings }, 0, 0, 1900, 1000, 2200); $rows.Add("$which`t$turn`t$State`t$name`tpixels`t$([int]$r[0])`t$([int]$r[1])"); Close-Settings $State $name (Wait-Settings) }
    foreach ($i in 1..$Timed) { Paced $State 'settings-again' { Open-Settings } 1600; Close-Settings $State 'settings-again' (Wait-Settings) }
  }
  if ($which -eq 'warm') { foreach ($k in 0xBB, 0x6B) { [G]::Keys(0x11, 0x31); Start-Sleep 1; $r = [G]::Look({ [G]::Keys(0x11, $k) }, 300, 100, 1200, 800, 1500); "text size, key $($k): first $([int]$r[0]) last $([int]$r[1])"; [G]::Keys(0x11, 0x30); Start-Sleep 1 } }
  if ($which -ne 'warm') { Everyday 'never-opened'; Resizes 'never-opened' 3 }
  Openings 'quiet' 3 3
  if ($which -ne 'warm') {
    # Left at the page that says the size of the text: the one a change made elsewhere reaches.
    Open-Settings; $w = Wait-Settings; Start-Sleep 1; $r = New-Object G+R; [void][G]::GetWindowRect($w, [ref]$r); [G]::Click($r.L + 95, $r.T + 116); Start-Sleep 1; Close-Settings 'closed' 'left' $w
    Everyday 'closed'; Resizes 'closed' 2
    foreach ($i in 1..3) { [G]::Keys(0x11, 0x30 + $i); Start-Sleep -Milliseconds 900; [G]::Keys(0x11, 0x10, 0x52); Start-Sleep -Milliseconds 2500 }; Start-Sleep 3
    Resizes 'working' 2; Openings 'working' 2 2
    $rows.Add("$which`t$turn`tworking`tagents`tcounts`t$(@(Get-ChildItem $bin -Filter 'running-*').Count)")
  }
  if ($app.HasExited) { $rows.Add("$which`t$turn`tend`tENDED BY ITSELF") }
  Get-Process Polyvibe*, codex -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2; Get-ChildItem $bin -Filter 'running-*' | Remove-Item -Force -ErrorAction SilentlyContinue
  $rows | Set-Content "$Output\turns.tsv"
}
Stop-Process -Id $other.Id -Force; $rows
exit 0
