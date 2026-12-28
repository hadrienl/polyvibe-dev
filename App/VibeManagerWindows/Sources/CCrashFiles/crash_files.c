// The application's side of the crash files (#905): see CCrashFiles.h.
#if defined(_WIN32)
#include "CCrashFiles.h"

#include <windows.h>
#include <werapi.h>
#include <wchar.h>

// The user's own list of the modules Windows Error Reporting may load: no administrator is needed.
static const wchar_t modules[] =
    L"Software\\Microsoft\\Windows\\Windows Error Reporting\\RuntimeExceptionHelperModules";

// Read by the helper from the other process: at the same address for the life of this one.
static PolyvibeCrashContext context;
static wchar_t registered[POLYVIBE_CRASH_FOLDER_LENGTH];

void polyvibe_crash_files_stop(const uint16_t *module) {
  context.is_on = 0;
  if (registered[0]) WerUnregisterRuntimeExceptionModule(registered, &context);
  registered[0] = 0;
  RegDeleteKeyValueW(HKEY_CURRENT_USER, modules, (const wchar_t *)module);
}

bool polyvibe_crash_files_start(const uint16_t *module, const uint16_t *folder) {
  polyvibe_crash_files_stop(module);
  if (wcslen((const wchar_t *)module) >= POLYVIBE_CRASH_FOLDER_LENGTH ||
      wcslen((const wchar_t *)folder) >= POLYVIBE_CRASH_FOLDER_LENGTH) {
    return false;
  }
  // The name of the value is the module's path; what it holds is not read.
  const DWORD value = 0;
  if (RegSetKeyValueW(HKEY_CURRENT_USER, modules, (const wchar_t *)module, REG_DWORD, &value,
                      sizeof value) != ERROR_SUCCESS) {
    return false;
  }
  context.magic = POLYVIBE_CRASH_MAGIC;
  context.size = sizeof context;
  wcscpy_s((wchar_t *)context.folder, POLYVIBE_CRASH_FOLDER_LENGTH, (const wchar_t *)folder);
  if (FAILED(WerRegisterRuntimeExceptionModule((const wchar_t *)module, &context))) {
    RegDeleteKeyValueW(HKEY_CURRENT_USER, modules, (const wchar_t *)module);
    return false;
  }
  wcscpy_s(registered, POLYVIBE_CRASH_FOLDER_LENGTH, (const wchar_t *)module);
  context.is_on = 1;
  return true;
}
#endif
