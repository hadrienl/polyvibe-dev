# Lab #924: the same steps on two versions, then their windows compared pixel by pixel.
param([string] $Before, [string] $After, [string] $Output)
$ErrorActionPreference = 'Stop'; $t = $env:RUNNER_TEMP; New-Item -ItemType Directory -Force "$Output\before", "$Output\after" | Out-Null
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System; using System.Drawing; using System.Drawing.Imaging; using System.Runtime.InteropServices; using System.Threading;
public static class P {
  [StructLayout(LayoutKind.Sequential)] struct HC { public uint Size; public uint Flags; public IntPtr Scheme; }
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool SystemParametersInfo(uint a, uint s, ref HC v, uint t);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessageTimeout(IntPtr w, uint m, IntPtr a, string b, uint f, uint t, out IntPtr r);
  [DllImport("user32.dll")] static extern void mouse_event(uint f, uint x, uint y, int d, UIntPtr e);
  [DllImport("user32.dll")] public static extern bool SetCursorPos(int x, int y);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w, int c);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
  public static bool Contrast(bool on) { var v = new HC(); v.Size = (uint)Marshal.SizeOf(v); if (!SystemParametersInfo(0x42, v.Size, ref v, 0)) return false; v.Flags = on ? v.Flags | 1 : v.Flags & ~1u; return SystemParametersInfo(0x43, v.Size, ref v, 2); }
  public static void Tell() { IntPtr r; SendMessageTimeout(new IntPtr(0xffff), 0x1a, IntPtr.Zero, "ImmersiveColorSet", 2, 2000, out r); }
  public static void Click(int x, int y) { SetCursorPos(x, y); Thread.Sleep(80); mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(80); }
  public static string Differ(string a, string b) {
    using (var x = new Bitmap(a)) using (var y = new Bitmap(b)) {
      int n = 0, l = 9999, u = 9999, r = 0, d = 0;
      for (int j = 0; j < x.Height; j++) for (int i = 0; i < x.Width; i++) if (x.GetPixel(i, j) != y.GetPixel(i, j)) { n++; l = Math.Min(l, i); r = Math.Max(r, i); u = Math.Min(u, j); d = Math.Max(d, j); }
      return n == 0 ? "same" : n + " pixels differ, " + l + "," + u + " to " + r + "," + d;
    }
  }
}
'@
[void][P]::SetProcessDPIAware(); Set-DisplayResolution -Width 1920 -Height 1080 -Force -ErrorAction SilentlyContinue | Out-Null
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'; New-Item $key -Force | Out-Null
function Theme([int] $Light) { Set-ItemProperty $key AppsUseLightTheme $Light -Type DWord; [P]::Tell(); Start-Sleep -Milliseconds 2500 }
$bin = New-Item -ItemType Directory -Force "$t\p\bin"; $null = New-Item -ItemType Directory -Force "$t\p\work"
& "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo "/out:$bin\codex.exe" "$PSScriptRoot\..\lab905\codex.cs" | Out-Null
Copy-Item "$PSScriptRoot\..\lab905\fake_codex.py" $bin
python "$PSScriptRoot\sessions924.py" "$t\p\data" "$t\p\codex" $bin "$t\p\work" 5
$env:PATH = "$bin;$env:PATH"; $env:CODEX_HOME = "$t\p\codex"; $env:LAB_PYTHON = (Get-Command python).Source; $names = New-Object Collections.Generic.List[string]
foreach ($which in 'before', 'after') {
  $exe = if ($which -eq 'before') { $Before } else { $After }
  function Open($Data) {
    $env:VIBE_DATA_DIRECTORY = $Data; $script:app = Start-Process $exe -PassThru
    while ($app.MainWindowHandle -eq 0) { if ($app.HasExited) { throw 'ended' }; Start-Sleep -Milliseconds 100; $app.Refresh() }
    $script:main = $app.MainWindowHandle; Start-Sleep 6; [void][P]::ShowWindow($main, 3); [void][P]::SetForegroundWindow($main); Start-Sleep 2
  }
  function Shut { [void]$app.CloseMainWindow(); if (-not $app.WaitForExit(15000)) { "not closed by itself ($which)"; $app.Kill() }; Start-Sleep 1 }
  function Shot([string] $Name, [int] $X = 960, [int] $Y = 1020) {
    [void][P]::SetCursorPos($X, $Y); Start-Sleep -Milliseconds 1200; $b = New-Object Drawing.Bitmap 1920, 1030; $g = [Drawing.Graphics]::FromImage($b); $g.CopyFromScreen(0, 0, 0, 0, $b.Size); $b.Save("$Output\$which\$Name.png"); $g.Dispose(); $b.Dispose()
    if ($which -eq 'before') { $names.Add($Name) }
  }
  Theme 1
  Open "$t\p\empty-$which"; Shot 'welcome-empty'; Shut
  Copy-Item -Recurse "$t\p\data" "$t\p\data-$which"; Open "$t\p\data-$which"; Shot 'opened'
  [System.Windows.Forms.SendKeys]::SendWait('^3'); Start-Sleep 2; Shot 'third-session'
  [P]::Click(100, 77); foreach ($c in 'C', 'o', 'd', 'e', 'x', ' ', '4') { [System.Windows.Forms.SendKeys]::SendWait($c); Start-Sleep -Milliseconds 90 }; Start-Sleep 1; Shot 'searched'
  [System.Windows.Forms.SendKeys]::SendWait('{BACKSPACE}2'); Start-Sleep 1; Shot 'searched-another'
  [System.Windows.Forms.SendKeys]::SendWait('^a{BACKSPACE}'); Start-Sleep 1; Shot 'search-emptied'
  [System.Windows.Forms.SendKeys]::SendWait('^2'); Start-Sleep 2; Shot 'second-session'
  [P]::Click(26, 24); Start-Sleep 1; Shot 'folded'
  Shut; Open "$t\p\data-$which"; Shot 'relaunched-folded'
  [P]::Click(26, 24); Start-Sleep 1; Shot 'unfolded'
  Theme 0; Shot 'dark'; Shot 'dark-hover' 1800 24; Theme 1; Shot 'light-again'; Shot 'light-hover' 1800 24
  [void][P]::Contrast($true); Start-Sleep 4; Shot 'contrast'; [void][P]::Contrast($false); Start-Sleep 4; Shot 'contrast-off'
  Theme 0; [void][P]::ShowWindow($main, 6); Start-Sleep 1; [void][P]::ShowWindow($main, 9); Start-Sleep 1; [void][P]::SetForegroundWindow($main); Shot 'dark-restored'
  $other = Start-Process cmd.exe -PassThru -ArgumentList '/k', 'title other'; Start-Sleep 2; [void][P]::ShowWindow($other.MainWindowHandle, 6); Start-Sleep 1; Shot 'dark-inactive'; Stop-Process -Id $other.Id -Force
  Theme 1; [void][P]::SetForegroundWindow($main); Start-Sleep 1; Shot 'light-active'
  Shut
}
foreach ($n in $names) { "{0,-20} {1}" -f $n, [P]::Differ("$Output\before\$n.png", "$Output\after\$n.png") }
exit 0
