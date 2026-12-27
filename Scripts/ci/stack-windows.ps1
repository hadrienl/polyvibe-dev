# The stack of the interface's thread (#881). SwiftCrossUI lays a window out by calls in one another,
# as deep as its views: on Windows' megabyte, the application ended without a word (0xC00000FD).
#
# Windows gives a thread its pages as it first goes down to them, and keeps them: what is committed
# is the most that was used since the application started, whichever window or size it was for.
#
# Dot-source it, then: Assert-Stack $process 'what was done with it'
Add-Type -Namespace PolyvibeStack -Name Native -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
static extern System.IntPtr OpenThread(uint access, bool inherit, uint thread);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
static extern System.IntPtr OpenProcess(uint access, bool inherit, int process);
[System.Runtime.InteropServices.DllImport("kernel32.dll")]
static extern bool CloseHandle(System.IntPtr handle);
[System.Runtime.InteropServices.DllImport("kernel32.dll", SetLastError = true)]
static extern bool ReadProcessMemory(System.IntPtr process, System.IntPtr address, byte[] bytes, System.IntPtr size, System.IntPtr read);
[System.Runtime.InteropServices.DllImport("ntdll.dll")]
static extern int NtQueryInformationThread(System.IntPtr thread, int kind, byte[] information, int size, System.IntPtr length);

// The bytes reserved for the thread's stack, and the most it has used, from its TEB.
public static long[] Read(int process, int thread) {
  System.IntPtr t = OpenThread(0x0040, false, (uint)thread), p = OpenProcess(0x0410, false, process);
  try {
    if (t == System.IntPtr.Zero || p == System.IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
    byte[] basic = new byte[48];
    int status = NtQueryInformationThread(t, 0, basic, basic.Length, System.IntPtr.Zero);
    if (status != 0) throw new System.Exception("NtQueryInformationThread: " + status);
    long teb = System.BitConverter.ToInt64(basic, 8);
    long top = At(p, teb + 0x08), lowest = At(p, teb + 0x10), bottom = At(p, teb + 0x1478);
    return new long[] { top - bottom, top - lowest };
  } finally {
    if (t != System.IntPtr.Zero) CloseHandle(t);
    if (p != System.IntPtr.Zero) CloseHandle(p);
  }
}
static long At(System.IntPtr process, long address) {
  byte[] bytes = new byte[8];
  if (!ReadProcessMemory(process, new System.IntPtr(address), bytes, new System.IntPtr(8), System.IntPtr.Zero))
    throw new System.ComponentModel.Win32Exception();
  return System.BitConverter.ToInt64(bytes, 0);
}
'@

# Fails when more than a quarter of the stack was used, or than `$Percent`: the room left is for the
# views to come.
function Assert-Stack([System.Diagnostics.Process] $Process, [string] $What, [int] $Percent = 25) {
  $Process.Refresh()
  # The first thread of a program is the one its interface runs on.
  $first = $Process.Threads | Sort-Object StartTime | Select-Object -First 1
  $reserved, $used = [PolyvibeStack.Native]::Read($Process.Id, $first.Id)
  $line = 'stack: {0:N0} KB used of {1:N0} KB, {2:P0} ({3})' -f ($used / 1KB), ($reserved / 1KB), ($used / $reserved), $What
  if ($reserved -lt 8MB -or $used * 100 -gt $reserved * $Percent) { throw "FAILED: $line" }
  Write-Host "OK: $line"
}
