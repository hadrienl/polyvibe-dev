// The application's side of the crash files (#905): see CCrashFiles.h.
#if defined(_WIN32)
#include "CCrashFiles.h"

#include <windows.h>
#include <stdbool.h>
#include <werapi.h>
#include <stdio.h>
#include <wchar.h>

// The user's own list of the modules Windows Error Reporting may load: no administrator is needed.
static const wchar_t modules[] =
    L"Software\\Microsoft\\Windows\\Windows Error Reporting\\RuntimeExceptionHelperModules";

// Read by the helpers from the other process: at the same address for the life of this one.
static PolyvibeCrashContext context;
static wchar_t registered[POLYVIBE_CRASH_FOLDER_LENGTH];

// The helper's process, what wakes it, and what it says once the file is written.
static HANDLE helper, request, done;
static LPTOP_LEVEL_EXCEPTION_FILTER previous;
static volatile LONG is_told;

// On the thread that stopped, in a process that cannot be trusted any more: nothing is allocated,
// nothing is written. Windows' own report goes on after it.
static LONG WINAPI tell(EXCEPTION_POINTERS *exception) {
  if (context.is_on) {
    if (InterlockedExchange(&is_told, 1) == 0) {
      context.thread = GetCurrentThreadId();
      context.exception = (uint64_t)(uintptr_t)exception;
      SetEvent(request);
    }
    // A second thread that stops waits too: it would end the process under the helper's eyes.
    const HANDLE either[] = {done, helper};
    // Written: nothing is left for the .dll to do. Otherwise it tries in its turn.
    if (WaitForMultipleObjects(2, either, FALSE, 10000) == WAIT_OBJECT_0) context.is_on = 0;
  }
  return previous ? previous(exception) : EXCEPTION_CONTINUE_SEARCH;
}

static void close_handle(HANDLE *handle) {
  if (*handle) CloseHandle(*handle);
  *handle = NULL;
}

static void stop_helper(void) {
  if (!helper) return;
  SetUnhandledExceptionFilter(previous);
  previous = NULL;
  // Woken with nothing wanted, it ends.
  SetEvent(request);
  close_handle(&helper);
  close_handle(&request);
  close_handle(&done);
}

static bool start_helper(const wchar_t *module) {
  wchar_t path[POLYVIBE_CRASH_FOLDER_LENGTH], command[POLYVIBE_CRASH_FOLDER_LENGTH + 128];
  wchar_t system[MAX_PATH];
  const size_t length = wcslen(module);
  if (length < 4 || _wcsicmp(module + length - 4, L".dll") != 0) return false;
  wcscpy_s(path, ARRAYSIZE(path), module);
  wcscpy_s(path + length - 4, ARRAYSIZE(path) - (length - 4), L".exe");
  if (!GetSystemDirectoryW(system, ARRAYSIZE(system))) return false;

  // These three, and nothing else of the application's, go to the helper.
  SECURITY_ATTRIBUTES inherited = {sizeof inherited, NULL, TRUE};
  HANDLE self = NULL;
  request = CreateEventW(&inherited, TRUE, FALSE, NULL);
  done = CreateEventW(&inherited, TRUE, FALSE, NULL);
  DuplicateHandle(GetCurrentProcess(), GetCurrentProcess(), GetCurrentProcess(), &self,
                  PROCESS_QUERY_INFORMATION | PROCESS_VM_READ | PROCESS_DUP_HANDLE |
                      PROCESS_TERMINATE | SYNCHRONIZE,
                  TRUE, 0);
  HANDLE handles[] = {self, request, done};
  // Room for one attribute: Windows asks for 48 bytes.
  _Alignas(16) unsigned char room[256];
  LPPROC_THREAD_ATTRIBUTE_LIST attributes = (LPPROC_THREAD_ATTRIBUTE_LIST)room;
  SIZE_T size = sizeof room;
  bool is_started = false;
  if (self && request && done && InitializeProcThreadAttributeList(attributes, 1, 0, &size)) {
    STARTUPINFOEXW startup = {0};
    startup.StartupInfo.cb = sizeof startup;
    startup.lpAttributeList = attributes;
    PROCESS_INFORMATION process = {0};
    if (UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles,
                                  sizeof handles, NULL, NULL) &&
        swprintf_s(command, ARRAYSIZE(command), L"\"%ls\" %llx %llx %llx %llx", path,
                   (unsigned long long)(uintptr_t)self, (unsigned long long)(uintptr_t)request,
                   (unsigned long long)(uintptr_t)done,
                   (unsigned long long)(uintptr_t)&context) > 0 &&
        CreateProcessW(path, command, NULL, NULL, TRUE,
                       EXTENDED_STARTUPINFO_PRESENT | CREATE_NO_WINDOW, NULL, system,
                       &startup.StartupInfo, &process)) {
      CloseHandle(process.hThread);
      helper = process.hProcess;
      is_started = true;
    }
    DeleteProcThreadAttributeList(attributes);
  }
  if (self) CloseHandle(self);
  if (!is_started) {
    close_handle(&request);
    close_handle(&done);
    return false;
  }
  // The agents started later are given none of them.
  SetHandleInformation(request, HANDLE_FLAG_INHERIT, 0);
  SetHandleInformation(done, HANDLE_FLAG_INHERIT, 0);
  is_told = 0;
  previous = SetUnhandledExceptionFilter(tell);
  return true;
}

static bool start_module(const wchar_t *module) {
  // The name of the value is the module's path; what it holds is not read.
  const DWORD value = 0;
  if (RegSetKeyValueW(HKEY_CURRENT_USER, modules, module, REG_DWORD, &value, sizeof value) !=
      ERROR_SUCCESS) {
    return false;
  }
  if (FAILED(WerRegisterRuntimeExceptionModule(module, &context))) {
    RegDeleteKeyValueW(HKEY_CURRENT_USER, modules, module);
    return false;
  }
  wcscpy_s(registered, POLYVIBE_CRASH_FOLDER_LENGTH, module);
  return true;
}

void polyvibe_crash_files_stop(const uint16_t *module) {
  context.is_on = 0;
  stop_helper();
  if (registered[0]) WerUnregisterRuntimeExceptionModule(registered, &context);
  registered[0] = 0;
  // Even when this launch registered nothing: an earlier one leaves its value when it ends.
  RegDeleteKeyValueW(HKEY_CURRENT_USER, modules, (const wchar_t *)module);
}

PolyvibeCrashKeeper polyvibe_crash_files_start(const uint16_t *module, const uint16_t *folder) {
  polyvibe_crash_files_stop(module);
  if (wcslen((const wchar_t *)module) >= POLYVIBE_CRASH_FOLDER_LENGTH ||
      wcslen((const wchar_t *)folder) >= POLYVIBE_CRASH_FOLDER_LENGTH) {
    return POLYVIBE_CRASH_NOBODY;
  }
  context.magic = POLYVIBE_CRASH_MAGIC;
  context.size = sizeof context;
  wcscpy_s((wchar_t *)context.folder, POLYVIBE_CRASH_FOLDER_LENGTH, (const wchar_t *)folder);
  const bool has_helper = start_helper((const wchar_t *)module);
  const bool has_module = start_module((const wchar_t *)module);
  context.is_on = has_helper || has_module;
  if (has_helper) return POLYVIBE_CRASH_HELPER;
  return has_module ? POLYVIBE_CRASH_WINDOWS_ALONE : POLYVIBE_CRASH_NOBODY;
}
#endif
