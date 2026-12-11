// The COM apartment WinUI runs in (#756): see CWinUIApartment.h.
#include "CWinUIApartment.h"

#include <windows.h>
#include <objbase.h>
#include <string.h>

// roapi.h's values, without its declaration of `RoInitialize` as imported.
enum { kSingleThreaded = 0, kMultiThreaded = 1 };

typedef HRESULT(WINAPI *RoInitializeFunction)(int);

static RoInitializeFunction original;
static DWORD mainThread;
static PolyvibeApartmentHook hook = {.firstRequest = -1};

// On the main thread, the first call that asks for the multi-threaded apartment — swift-winui's —
// asks for the single-threaded one. Any other thread, or call, is passed on as it is.
static HRESULT WINAPI redirected_ro_initialize(int type) {
  if (GetCurrentThreadId() != mainThread) return original(type);
  hook.mainThreadCalls += 1;
  if (hook.firstRequest != -1 || type != kMultiThreaded) {
    if (hook.firstRequest == -1) hook.firstRequest = type;
    return original(type);
  }
  hook.firstRequest = type;
  HRESULT result = original(kSingleThreaded);
  hook.singleThreadedResult = result;
  if (result == RPC_E_CHANGED_MODE) {
    // Already in the multi-threaded apartment: what the caller asked for, as without this.
    hook.fellBack = 1;
    result = original(type);
  }
  hook.returnedResult = result;
  return result;
}

int32_t polyvibe_apartment_redirect_ro_initialize(void) {
  hook.requested = 1;
  mainThread = GetCurrentThreadId();
  // The function the slots hold once the loader has bound them: combase's, which
  // api-ms-win-core-winrt-l1-1-0.dll forwards to.
  HMODULE combase = LoadLibraryW(L"combase.dll");
  FARPROC bound = combase != NULL ? GetProcAddress(combase, "RoInitialize") : NULL;
  if (bound == NULL) return 0;
  original = (RoInitializeFunction)bound;

  BYTE *base = (BYTE *)GetModuleHandleW(NULL);
  IMAGE_DOS_HEADER *dos = (IMAGE_DOS_HEADER *)base;
  IMAGE_NT_HEADERS *headers = (IMAGE_NT_HEADERS *)(base + dos->e_lfanew);
  IMAGE_DATA_DIRECTORY imports = headers->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];
  if (imports.VirtualAddress == 0) return 0;

  int32_t patched = 0;
  for (IMAGE_IMPORT_DESCRIPTOR *library = (IMAGE_IMPORT_DESCRIPTOR *)(base + imports.VirtualAddress);
       library->Name != 0; library++) {
    IMAGE_THUNK_DATA *slot = (IMAGE_THUNK_DATA *)(base + library->FirstThunk);
    IMAGE_THUNK_DATA *name = library->OriginalFirstThunk != 0
                                 ? (IMAGE_THUNK_DATA *)(base + library->OriginalFirstThunk)
                                 : NULL;
    for (; slot->u1.Function != 0; slot++, name = name != NULL ? name + 1 : NULL) {
      int matches = slot->u1.Function == (ULONG_PTR)bound;
      if (!matches && name != NULL && !IMAGE_SNAP_BY_ORDINAL(name->u1.Ordinal)) {
        IMAGE_IMPORT_BY_NAME *byName = (IMAGE_IMPORT_BY_NAME *)(base + name->u1.AddressOfData);
        matches = strcmp((const char *)byName->Name, "RoInitialize") == 0;
      }
      if (!matches) continue;
      DWORD protection = 0;
      if (!VirtualProtect(&slot->u1.Function, sizeof(slot->u1.Function), PAGE_READWRITE,
                          &protection)) {
        continue;
      }
      slot->u1.Function = (ULONG_PTR)redirected_ro_initialize;
      VirtualProtect(&slot->u1.Function, sizeof(slot->u1.Function), protection, &protection);
      patched += 1;
    }
  }
  hook.patchedSlots = patched;
  return patched;
}

PolyvibeApartmentHook polyvibe_apartment_hook_report(void) { return hook; }

int32_t polyvibe_apartment_first_instance(const uint16_t *name) {
  HANDLE mutex = CreateMutexW(NULL, FALSE, (LPCWSTR)name);
  // Not created: most often it exists already under another security context (an elevated
  // instance gives ERROR_ACCESS_DENIED). Kept in the multi-threaded apartment, where a second
  // instance still ends instead of hanging.
  if (mutex == NULL) return 0;
  if (GetLastError() == ERROR_ALREADY_EXISTS) {
    CloseHandle(mutex);
    return 0;
  }
  // Kept open for the life of the process: the next launches see it.
  return 1;
}

int32_t polyvibe_apartment_current(int32_t *type, int32_t *qualifier) {
  APTTYPE apartment = APTTYPE_CURRENT;
  APTTYPEQUALIFIER detail = APTTYPEQUALIFIER_NONE;
  HRESULT result = CoGetApartmentType(&apartment, &detail);
  *type = (int32_t)apartment;
  *qualifier = (int32_t)detail;
  return (int32_t)result;
}
