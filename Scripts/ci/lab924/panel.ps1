# Lab #924: what ends the application when the floating panel is closed (#905).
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
$other = Start-Process powershell.exe -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', '"Add-Type -AssemblyName System.Windows.Forms; $f = New-Object Windows.Forms.Form; $f.Text = \"other924\"; [Windows.Forms.Application]::Run($f)"'
$aside = [IntPtr]::Zero; foreach ($i in 1..60) { Start-Sleep -Milliseconds 250; $aside = [G]::FindWindowW([NullString]::Value, 'other924'); if ($aside -ne [IntPtr]::Zero) { break } }
if ($aside -eq [IntPtr]::Zero) { throw 'no other window' }; [void][G]::ShowWindow($aside, 5)
$dumps = New-Item -ItemType Directory -Force "$t\dumps"
if ($How -eq 'dumps') { $k = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps\Polyvibe.exe'; $null = New-Item $k -Force; Set-ItemProperty $k DumpFolder $dumps.FullName -Type ExpandString; Set-ItemProperty $k DumpType 2 -Type DWord; Set-ItemProperty $k DumpCount 5 -Type DWord }
$sym = "`"$Symbols;srv*$t\cache*https://msdl.microsoft.com/download/symbols`""
$clock = [Diagnostics.Stopwatch]::StartNew(); $launch = 0
while ($clock.Elapsed.TotalMinutes -lt 9 -and $launch -lt 4) {
  $launch++; Theme 1; Copy-Item -Recurse "$t\p\data" "$t\p\data-$launch"; $env:VIBE_DATA_DIRECTORY = "$t\p\data-$launch"
  $app = Start-Process $Executable -PassThru -ArgumentList '-requests.floatingPanel.shown.v1', 'YES', '-requests.floatingPanel.idle.v1', 'avatarOnly' -RedirectStandardError "$Output\err-$launch.txt" -RedirectStandardOutput "$Output\out-$launch.txt"; $null = $app.Handle
  while ($app.MainWindowHandle -eq 0) { Start-Sleep -Milliseconds 100; $app.Refresh() }
  $main = $app.MainWindowHandle; Start-Sleep 5; [void][G]::ShowWindow($main, 3); [void][G]::SetForegroundWindow($main); Start-Sleep 2
  function Mine { $f = [G]::GetForegroundWindow(); if ($f -ne $main -and [G]::Owner($f) -eq $app.Id) { $f } else { [IntPtr]::Zero } }
  if ($How -eq 'debugger') {
    Set-Content "$t\end.cdb" @(".logopen $Output\stack-$launch.txt", 'sxd *', 'sxe -c ".echo ACCESS; .lastevent; lm vm Microsoft_UI_Xaml; r; k 120; gn" av', 'sxe -c ".echo FASTFAIL; .lastevent; k 120; gn" sbo', 'sxe -c ".echo ILLEGAL; .lastevent; k 120; gn" ii', 'bp ntdll!RtlExitUserProcess ".echo EXIT; k 60; gc"', 'g')
    $d = Start-Process $cdb -PassThru -NoNewWindow -RedirectStandardOutput "$Output\cdb-$launch.txt" -ArgumentList '-p', $app.Id, '-y', $sym, '-cf', "$t\end.cdb"; Start-Sleep 20
  }
  $panel = [IntPtr]::Zero; $seen = @{}
  foreach ($round in 1..14) {
    [void][G]::SetForegroundWindow($aside); foreach ($i in 1..30) { Start-Sleep -Milliseconds 100; $panel = [G]::Panel($app.Id); if ($panel -ne [IntPtr]::Zero) { break } }
    if ($app.HasExited) { "launch $launch round $round ended when the application went behind"; break }
    if ($panel -eq [IntPtr]::Zero) { "launch $launch round $round no panel (front $([G]::GetForegroundWindow() -eq $aside))"; if ($round -ge 3 -and -not $seen.Count) { break } }
    else {
      $seen["$panel"] = 1; Start-Sleep -Milliseconds 700
      if ($launch -eq 1 -and $round -eq 1) { $b = New-Object Drawing.Bitmap 1920, 1080; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$Output\panel.png"); $g.Dispose(); $b.Dispose() }
      $r = New-Object G+R; [void][G]::GetWindowRect($panel, [ref]$r)
      $by = ('message', 'button', 'command', 'button')[$launch % 4]
      if ($by -eq 'button') { [G]::Click($r.Rr - 28, $r.T + 14) } elseif ($by -eq 'message') { [void][G]::PostMessageW($panel, 0x10, [IntPtr]::Zero, [IntPtr]::Zero) } else { [void][G]::PostMessageW($panel, 0x112, [IntPtr]0xF060, [IntPtr]::Zero) }
      Start-Sleep -Milliseconds 900; "launch $launch round $round closed by $by`: still a window $([G]::IsWindow($panel)), visible $([G]::IsWindowVisible($panel)), application ended $($app.HasExited)"
    }
    if ($app.HasExited) { "launch $launch round $round ended when the panel was closed"; break }
    Theme ($round % 2); Start-Sleep -Milliseconds 900; if ($app.HasExited) { "launch $launch round $round ended when the theme changed"; break }
    [void][G]::SetForegroundWindow($main); Start-Sleep -Milliseconds 900; if ($app.HasExited) { "launch $launch round $round ended when the application came back"; break }
  }
  "launch $launch panels seen $($seen.Count)"
  Start-Sleep 6; "launch $launch rounds $round ended $($app.HasExited) code $(if ($app.HasExited) { '{0:x}' -f $app.ExitCode }) at $([int]$clock.Elapsed.TotalSeconds) s"
  if ($d) { Stop-Process -Id $d.Id -Force -ErrorAction SilentlyContinue }; Get-Process Polyvibe* -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue; Start-Sleep 2
}
"dumps: $(Get-ChildItem $dumps | ForEach-Object { "$($_.Name) $([int]($_.Length / 1MB)) MB" })"
foreach ($f in Get-ChildItem $dumps -Filter *.dmp | Select-Object -First 3) { & $cdb -z $f.FullName -y $sym.Trim('"') -c '.ecxr; .lastevent; lm vm Microsoft_UI_Xaml; r; k 120; q' | Set-Content "$Output\dump-$($f.BaseName).txt" }
exit 0
