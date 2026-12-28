# Lab #924: what the handles are, and the calls that opened those still open.
param([string] $Executable, [string] $Symbols, [string] $Output)
$PSNativeCommandUseErrorActionPreference = $false
New-Item -ItemType Directory -Force $Output | Out-Null
Add-Type @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices;
public static class H {
  [DllImport("ntdll.dll")] static extern int NtQueryInformationProcess(IntPtr p, int c, IntPtr b, int n, out int r);
  [DllImport("ntdll.dll")] static extern int NtQueryObject(IntPtr h, int c, IntPtr b, int n, out int r);
  public static Dictionary<long, string> All(IntPtr p) {
    var names = new Dictionary<int, string>(); int r; int n = 1 << 20; IntPtr b = Marshal.AllocHGlobal(n);
    NtQueryObject(IntPtr.Zero, 3, b, n, out r); long at = b.ToInt64() + 8;
    for (int i = 0, t = Marshal.ReadInt32(b); i < t; i++) { var e = new IntPtr(at);
      names[Marshal.ReadByte(e, 90)] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(e, 8), (Marshal.ReadInt16(e) & 0xFFFF) / 2);
      at += 104 + (((Marshal.ReadInt16(e, 2) & 0xFFFF) + 7) & ~7); }
    Marshal.FreeHGlobal(b); n = 1 << 25; b = Marshal.AllocHGlobal(n); var all = new Dictionary<long, string>();
    int s = NtQueryInformationProcess(p, 51, b, n, out r); if (s != 0) throw new Exception("0x" + s.ToString("x"));
    for (long i = 0, t = Marshal.ReadInt64(b); i < t; i++) { long e = b.ToInt64() + 16 + i * 40;
      int k = Marshal.ReadInt32(new IntPtr(e + 28)); all[Marshal.ReadInt64(new IntPtr(e))] = names.ContainsKey(k) ? names[k] : "type" + k; }
    Marshal.FreeHGlobal(b); return all; }
}
'@
function Show-Types($When) {
  $all = [H]::All($app.Handle)
  Write-Host ("{0}: {1} handles, {2} threads: {3}" -f $When, $all.Count, $app.Threads.Count, (($all.Values | Group-Object | Sort-Object Count -Descending | Select-Object -First 9 | ForEach-Object { "$($_.Name) $($_.Count)" }) -join ', '))
  $app.Refresh(); $all
}
$run = Start-Process pwsh -PassThru -WindowStyle Hidden -RedirectStandardOutput "$Output\run.log" -RedirectStandardError "$Output\run.err.log" -ArgumentList '-NoProfile', '-File', "`"$PSScriptRoot\..\lab905\run.ps1`"", '-Executable', "`"$Executable`"", '-Output', "`"$Output\run`"", '-Scenario', 'ask-quota-mixed'
$until = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $until -and -not ($app = Get-Process Polyvibe -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1)) { Start-Sleep -Milliseconds 200 }
if (-not $app) { Get-Content "$Output\run*.log"; throw 'not opened' }
foreach ($i in 0..7) { $null = Show-Types "+$([int]((Get-Date) - $app.StartTime).TotalSeconds) s"; Start-Sleep -Seconds 6 }
$cdb = "${env:ProgramFiles(x86)}\Windows Kits\10\Debuggers\x64\cdb.exe"
$null = & $cdb -pv -p $app.Id -c '.echo x; qd' 2>&1
$before = [H]::All($app.Handle)
& $cdb -p $app.Id -c '!htrace -enable 0x10000; qd' 2>&1 | Select-Object -Last 4
Start-Sleep -Seconds 15
$after = Show-Types 'traced'
& $cdb -p $app.Id -y "$Symbols;srv*$env:RUNNER_TEMP\cache*https://msdl.microsoft.com/download/symbols" -c ".logopen $Output\htrace.txt; !htrace; .logclose; qd" > $null 2>&1
$after.GetEnumerator() | ForEach-Object { '{0:x} {1}' -f $_.Key, $_.Value } | Set-Content "$Output\types.txt"
$before.Keys | ForEach-Object { '{0:x}' -f $_ } | Set-Content "$Output\before.txt"
Get-Content "$Output\run.log" -Tail 12
Stop-Process -Id $run.Id -Force -ErrorAction SilentlyContinue
Get-Process Polyvibe* -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
python "$PSScriptRoot\htrace.py" $Output
