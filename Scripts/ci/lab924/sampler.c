// Lab #924: the stack of a program's first thread, every few milliseconds. The thread is suspended
// only while its stack is copied; the calls are read from the copy.
// sampler <process> <thread> <samples> <names> <stop file> <symbol path>
#include <windows.h>
#include <dbghelp.h>
#include <stdio.h>
#pragma comment(lib, "dbghelp.lib")
#pragma comment(lib, "winmm.lib")
#pragma comment(lib, "ntdll.lib")
#define STACK (4 << 20)
static BYTE *copy; static DWORD64 from; static SIZE_T held; static HANDLE process;
static BOOL CALLBACK read_memory(HANDLE p, DWORD64 at, PVOID into, DWORD size, LPDWORD got) {
  SIZE_T done = 0;
  if (at >= from && at + size <= from + held) { memcpy(into, copy + (at - from), size); *got = size; return TRUE; }
  BOOL ok = ReadProcessMemory(process, (void *)at, into, size, &done); *got = (DWORD)done; (void)p; return ok;
}
LONG NTAPI NtQueryInformationThread(HANDLE, int, PVOID, ULONG, PULONG);
static DWORD64 *seen; static size_t count, room;
static int by_value(const void *a, const void *b) { DWORD64 x = *(const DWORD64 *)a, y = *(const DWORD64 *)b; return (x > y) - (x < y); }
int main(int n, char **v) {
  if (n < 7) return 2;
  struct { LONG status; PVOID teb; HANDLE ids[2]; ULONG_PTR affinity; LONG priority, base; } basic;
  DWORD64 base = 0; SIZE_T done; LARGE_INTEGER frequency, now; long samples = 0; double worst = 0;
  process = OpenProcess(PROCESS_ALL_ACCESS, FALSE, atoi(v[1]));
  HANDLE thread = OpenThread(THREAD_ALL_ACCESS, FALSE, atoi(v[2]));
  if (!process || !thread) { printf("open %lu\n", GetLastError()); return 1; }
  if (NtQueryInformationThread(thread, 0, &basic, sizeof basic, NULL) != 0) return 1;
  ReadProcessMemory(process, (BYTE *)basic.teb + 8, &base, 8, &done);
  copy = malloc(STACK); QueryPerformanceFrequency(&frequency); timeBeginPeriod(1);
  SetPriorityClass(GetCurrentProcess(), HIGH_PRIORITY_CLASS);
  // No symbol is looked for while it samples.
  SymSetOptions(SYMOPT_DEFERRED_LOADS | SYMOPT_IGNORE_NT_SYMPATH | SYMOPT_FAIL_CRITICAL_ERRORS);
  SymInitialize(process, "C:\\nothing", TRUE);
  FILE *out = fopen(v[3], "wb"); char path[1000]; snprintf(path, sizeof path, "%s.raw", v[4]); FILE *raw = fopen(path, "wb"); setvbuf(raw, NULL, _IOFBF, 8 << 20); DWORD modules = GetTickCount();
  while (GetFileAttributesA(v[5]) == INVALID_FILE_ATTRIBUTES && WaitForSingleObject(process, 0) == WAIT_TIMEOUT) {
    CONTEXT context = {0}; context.ContextFlags = CONTEXT_FULL; LARGE_INTEGER after;
    if (SuspendThread(thread) == (DWORD)-1) break;
    QueryPerformanceCounter(&now);
    GetThreadContext(thread, &context); from = context.Rsp; held = 0;
    SIZE_T size = base > from ? (SIZE_T)(base - from) : 0; if (size > STACK) size = STACK;
    ReadProcessMemory(process, (void *)from, copy, size, &held);
    ResumeThread(thread); QueryPerformanceCounter(&after);
    double took = (after.QuadPart - now.QuadPart) * 1000.0 / frequency.QuadPart; if (took > worst) worst = took;
    double at = (double)now.QuadPart / frequency.QuadPart;
    // The stacks are read once the measure ends: reading one takes longer than the pause it is in.
    // One that waits where the last one waited is written without its stack.
    static DWORD64 waited; static int same; DWORD kept = (DWORD)held;
    if (context.Rip == waited && same) kept = 0;
    same = context.Rip == waited; waited = context.Rip;
    fwrite(&at, 8, 1, raw); fwrite(&context, sizeof context, 1, raw); fwrite(&kept, 4, 1, raw); fwrite(copy, 1, kept, raw); samples++;
    if (GetTickCount() - modules > 3000) { SymRefreshModuleList(process); modules = GetTickCount(); }
    Sleep(4);
  }
  fclose(raw); SymRefreshModuleList(process); raw = fopen(path, "rb"); double at; CONTEXT context; DWORD kept; long cut = 0;
  static DWORD64 stack[6000]; DWORD depth = 0;
  while (fread(&at, 8, 1, raw) == 1 && fread(&context, sizeof context, 1, raw) == 1 && fread(&kept, 4, 1, raw) == 1) {
    if (kept) {
      fread(copy, 1, kept, raw); from = context.Rsp; held = kept; depth = 0;
      STACKFRAME64 frame = {0}; frame.AddrPC.Offset = context.Rip; frame.AddrFrame.Offset = context.Rbp; frame.AddrStack.Offset = context.Rsp;
      frame.AddrPC.Mode = frame.AddrFrame.Mode = frame.AddrStack.Mode = AddrModeFlat;
      while (depth < 6000 && StackWalk64(IMAGE_FILE_MACHINE_AMD64, process, thread, &frame, &context, read_memory, SymFunctionTableAccess64, SymGetModuleBase64, NULL) && frame.AddrPC.Offset)
        stack[depth++] = frame.AddrPC.Offset;
      if (depth == 6000) cut++;
      for (DWORD i = 0; i < depth; i++) { if (count == room) { room = room ? room * 2 : 1 << 20; seen = realloc(seen, room * 8); } seen[count++] = stack[i]; }
      if (count > 1 << 22) { qsort(seen, count, 8, by_value); size_t k = 0; for (size_t i = 0; i < count; i++) if (!k || seen[k - 1] != seen[i]) seen[k++] = seen[i]; count = k; }
    }
    fwrite(&at, 8, 1, out); fwrite(&depth, 4, 1, out); fwrite(stack, 8, depth, out);
  }
  fclose(raw); remove(path); fclose(out); printf("%ld cut, ", cut); printf("%ld samples, suspended %.2f ms at worst\n", samples, worst);
  qsort(seen, count, 8, by_value);
  SymCleanup(process);
  SymSetOptions(SYMOPT_DEFERRED_LOADS | SYMOPT_FAIL_CRITICAL_ERRORS | SYMOPT_UNDNAME);
  SymInitialize(process, v[6], TRUE);
  FILE *names = fopen(v[4], "wb"); DWORD64 last = 0; BYTE room2[sizeof(SYMBOL_INFO) + 4000]; SYMBOL_INFO *s = (SYMBOL_INFO *)room2;
  for (size_t i = 0; i < count; i++) {
    if (i && seen[i] == last) continue; last = seen[i];
    IMAGEHLP_MODULE64 m = {0}; m.SizeOfStruct = sizeof m; DWORD64 off = 0; s->SizeOfStruct = sizeof *s; s->MaxNameLen = 3999;
    // A return address: the call is just before.
    BOOL named = SymFromAddr(process, last - 1, &off, s); SymGetModuleInfo64(process, last, &m);
    fprintf(names, "%llx\t%s\t%s\n", last, m.ModuleName, named ? s->Name : "?");
  }
  fclose(names); return 0;
}
