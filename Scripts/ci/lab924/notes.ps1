# Lab #924: what ends the application when the notes' window is closed (#905).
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
  [DllImport("user32.dll")] static extern bool EnumWindows(Each e, IntPtr p);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr w);
  [DllImport("user32.dll", EntryPoint = "GetWindowLongPtrW")] static extern IntPtr GetLong(IntPtr w, int i);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr FindWindowW(string c, string n);
  // The one window of the program that is never activated.
  public static IntPtr Panel(int process) { IntPtr found = IntPtr.Zero; EnumWindows((w, p) => { if (Owner(w) == process && IsWindowVisible(w) && (GetLong(w, -20).ToInt64() & 0x08000000) != 0) { found = w; return false; } return true; }, IntPtr.Zero); return found; }
  [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr w, uint c);
  public static IntPtr Owned(int process, IntPtr main) { IntPtr found = IntPtr.Zero; EnumWindows((w, p) => { if (Owner(w) == process && w != main && IsWindowVisible(w) && GetWindow(w, 4) == main && (GetLong(w, -16).ToInt64() & 0x00C00000) == 0x00C00000) { found = w; return false; } return true; }, IntPtr.Zero); return found; }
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
$rounds = 0


$env:VIBE_DATA_DIRECTORY = "$t\p\data"; $report = "$Output\report.json"; $env:POLYVIBE_CREATION_REPORT = $report
function Ask([string] $Line) { [IO.File]::WriteAllText("$report.part", $Line); Move-Item -Force "$report.part" "$report.command" }
function Until([string] $What, [scriptblock] $If, [int] $Seconds = 30) {
  $end = (Get-Date).AddSeconds($Seconds)
  while ((Get-Date) -lt $end) { if ($app.HasExited) { "ENDED: $What, code $('{0:x}' -f $app.ExitCode)"; exit 1 }
    try { $r = Get-Content $report -Raw -Encoding UTF8 | ConvertFrom-Json; if (& $If $r) { return } } catch { $null = $_ }; Start-Sleep -Milliseconds 100 }
  "TIMEOUT: $What"; Get-Content $report -Raw; exit 1
}
$app = Start-Process $Executable -PassThru -RedirectStandardError "$Output\err.txt" -RedirectStandardOutput "$Output\out.txt"; $null = $app.Handle
while ($app.MainWindowHandle -eq 0) { Start-Sleep -Milliseconds 100; $app.Refresh() }
$main = $app.MainWindowHandle; Until 'the sessions' { param($r) $r.sessions -ge 5 } 120; Start-Sleep 3
$n = 0
foreach ($round in 1..3) { foreach ($by in 'message', 'command', 'button') {
  $n++; $name = "Codex $($n % 2 + 1)"; Ask "select $name"; Until "$name selected" { param($r) $r.selected -eq $name }; Start-Sleep 1
  Ask 'screen notes'; Until 'notes' { param($r) $r.screen -eq 'notes' }; Ask 'screen notesWindow'; Until 'notes window' { param($r) $r.screen -eq 'notesWindow' }; Start-Sleep 2
  $w = [G]::Owned($app.Id, $main); if ($w -eq [IntPtr]::Zero) { "round $round ${by}: no window"; exit 1 }
  $r = New-Object G+R; [void][G]::GetWindowRect($w, [ref]$r)
  if ($by -eq 'button') { [G]::Click($r.Rr - 28, $r.T + 14) } elseif ($by -eq 'message') { [void][G]::PostMessageW($w, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) } else { [void][G]::PostMessageW($w, 0x112, [IntPtr]0xF060, [IntPtr]::Zero) }
  Start-Sleep 1; $gone = -not [G]::IsWindow($w); Theme ($n % 2); Start-Sleep 1; Ask "select Codex $(($n + 1) % 2 + 1)"; Start-Sleep 1
  "round $round closed by ${by}: window gone $gone, application ended $($app.HasExited)"; if ($app.HasExited -or -not $gone) { exit 1 }
} }
"OK: $n closings"; Stop-Process -Id $app.Id -Force; exit 0
