// PolyvibeCrash.dll (#905): what Windows Error Reporting calls, in WerFault.exe, when a Polyvibe
// that registered it stops dead (CCrashFiles.h). It keeps a small file: the stacks of the threads,
// the modules and their versions, never the heap, the environment or the command line. Three at
// most.
//
// It never claims the crash: Windows reports it as it would have without it. Built alone, by
// Scripts/windows/crash-helper.ps1, with the C runtime inside: WerFault.exe loads nothing else.
#include <windows.h>
#include <werapi.h>
#include <dbghelp.h>
#include <stddef.h>
#include <stdio.h>
#include <wchar.h>

#include "CCrashFiles.h"

#define KEPT 3
// The folder's own name: nothing is written, nor deleted, in another.
static const wchar_t folder_name[] = L"\\CrashDumps";

static BOOL is_ours(const wchar_t *folder) {
  const size_t length = wcslen(folder), name = wcslen(folder_name);
  if (length <= name || _wcsicmp(folder + length - name, folder_name) != 0) return FALSE;
  const DWORD attributes = GetFileAttributesW(folder);
  // Not through a link to another folder.
  return attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY) &&
         !(attributes & FILE_ATTRIBUTE_REPARSE_POINT);
}

// Deletes the oldest files of `pattern` until `kept` are left: their names begin with their date.
static void prune(const wchar_t *folder, const wchar_t *pattern, int kept) {
  wchar_t path[2048];
  // Bounded: a file that cannot be deleted would be found again.
  for (int turn = 0; turn < 64; turn++) {
    wchar_t oldest[MAX_PATH] = L"";
    int count = 0;
    WIN32_FIND_DATAW found;
    if (swprintf_s(path, ARRAYSIZE(path), L"%ls\\%ls", folder, pattern) < 0) return;
    HANDLE search = FindFirstFileW(path, &found);
    if (search == INVALID_HANDLE_VALUE) return;
    do {
      count += 1;
      if (!oldest[0] || wcscmp(found.cFileName, oldest) < 0) {
        wcscpy_s(oldest, ARRAYSIZE(oldest), found.cFileName);
      }
    } while (FindNextFileW(search, &found));
    FindClose(search);
    if (count <= kept) return;
    if (swprintf_s(path, ARRAYSIZE(path), L"%ls\\%ls", folder, oldest) < 0) return;
    if (!DeleteFileW(path)) return;
  }
}

static void keep(const WER_RUNTIME_EXCEPTION_INFORMATION *information, const wchar_t *folder) {
  wchar_t draft[2048], file[2048];
  SYSTEMTIME now;
  GetSystemTime(&now);
  const DWORD process = GetProcessId(information->hProcess);
  if (swprintf_s(file, ARRAYSIZE(file), L"%ls\\Polyvibe-%04u%02u%02u-%02u%02u%02u-%lu.dmp", folder,
                 now.wYear, now.wMonth, now.wDay, now.wHour, now.wMinute, now.wSecond,
                 process) < 0 ||
      swprintf_s(draft, ARRAYSIZE(draft), L"%ls.tmp", file) < 0) {
    return;
  }
  prune(folder, L"Polyvibe-*.tmp", 0);
  HANDLE output = CreateFileW(draft, GENERIC_READ | GENERIC_WRITE, 0, NULL, CREATE_ALWAYS,
                              FILE_ATTRIBUTE_NORMAL, NULL);
  if (output == INVALID_HANDLE_VALUE) return;
  EXCEPTION_RECORD record = information->exceptionRecord;
  CONTEXT registers = information->context;
  EXCEPTION_POINTERS pointers;
  pointers.ExceptionRecord = &record;
  pointers.ContextRecord = &registers;
  MINIDUMP_EXCEPTION_INFORMATION exception;
  exception.ThreadId = GetThreadId(information->hThread);
  exception.ExceptionPointers = &pointers;
  exception.ClientPointers = FALSE;
  // Of the stacks, what is needed to read the calls: the rest is blanked. The folders of the
  // modules, which hold the user's name, are left out too.
  const MINIDUMP_TYPE type = (MINIDUMP_TYPE)(
      MiniDumpNormal | MiniDumpWithThreadInfo | MiniDumpWithUnloadedModules | MiniDumpFilterMemory |
      MiniDumpFilterModulePaths);
  const BOOL is_written = MiniDumpWriteDump(
      information->hProcess, process, output, type, &exception, NULL, NULL);
  CloseHandle(output);
  // Under its name once it is whole.
  if (!is_written || !MoveFileExW(draft, file, MOVEFILE_REPLACE_EXISTING)) {
    DeleteFileW(draft);
    return;
  }
  prune(folder, L"Polyvibe-*.dmp", KEPT);
}

__declspec(dllexport) HRESULT WINAPI OutOfProcessExceptionEventCallback(
    PVOID address, const PWER_RUNTIME_EXCEPTION_INFORMATION information, BOOL *is_claimed,
    PWSTR event_name, PDWORD size, PDWORD signature_count) {
  (void)event_name, (void)size, (void)signature_count;
  if (is_claimed) *is_claimed = FALSE;
  if (!address || !information ||
      information->dwSize < offsetof(WER_RUNTIME_EXCEPTION_INFORMATION, pwszReportId)) {
    return S_OK;
  }
  // Since Windows 10 2004: a report the process survives is no crash.
  if (information->dwSize > offsetof(WER_RUNTIME_EXCEPTION_INFORMATION, bIsFatal) &&
      !information->bIsFatal) {
    return S_OK;
  }
  PolyvibeCrashContext context;
  SIZE_T read = 0;
  if (!ReadProcessMemory(information->hProcess, address, &context, sizeof context, &read) ||
      read != sizeof context || context.magic != POLYVIBE_CRASH_MAGIC ||
      context.size != sizeof context || !context.is_on) {
    return S_OK;
  }
  context.folder[POLYVIBE_CRASH_FOLDER_LENGTH - 1] = 0;
  const wchar_t *folder = (const wchar_t *)context.folder;
  if (is_ours(folder)) keep(information, folder);
  return S_OK;
}

// Asked for by Windows beside the first, and never called: no crash is claimed.
__declspec(dllexport) HRESULT WINAPI OutOfProcessExceptionEventSignatureCallback(
    PVOID address, const PWER_RUNTIME_EXCEPTION_INFORMATION information, DWORD index, PWSTR name,
    PDWORD name_size, PWSTR value, PDWORD value_size) {
  (void)address, (void)information, (void)index, (void)name, (void)name_size, (void)value;
  (void)value_size;
  return E_NOTIMPL;
}

__declspec(dllexport) HRESULT WINAPI OutOfProcessExceptionEventDebuggerLaunchCallback(
    PVOID address, const PWER_RUNTIME_EXCEPTION_INFORMATION information, PBOOL is_custom,
    PWSTR debugger, PDWORD size, PBOOL is_automatic) {
  (void)address, (void)information, (void)debugger, (void)size, (void)is_automatic;
  if (is_custom) *is_custom = FALSE;
  return S_OK;
}
