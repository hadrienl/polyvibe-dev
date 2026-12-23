#define COBJMACROS
#define INITGUID
#include "CFolderPicker.h"
#include <windows.h>
#include <shobjidl.h>
#include <wchar.h>

uint16_t *polyvibe_choose_folder(void *owner, const uint16_t *title, const uint16_t *button,
                                 const uint16_t *initial) {
  IFileOpenDialog *dialog = NULL;
  // The window's thread is a single-threaded apartment already (CWinUIApartment).
  if (FAILED(CoCreateInstance(&CLSID_FileOpenDialog, NULL, CLSCTX_INPROC_SERVER,
                              &IID_IFileOpenDialog, (void **)&dialog)))
    return NULL;
  DWORD options = 0;
  IFileOpenDialog_GetOptions(dialog, &options);
  // Folders only, and only those with a path: the agent's process starts in it.
  IFileOpenDialog_SetOptions(dialog,
                             options | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST);
  IFileOpenDialog_SetTitle(dialog, (LPCWSTR)title);
  IFileOpenDialog_SetOkButtonLabel(dialog, (LPCWSTR)button);
  if (initial) {
    IShellItem *folder = NULL;
    if (SUCCEEDED(SHCreateItemFromParsingName((LPCWSTR)initial, NULL, &IID_IShellItem,
                                              (void **)&folder))) {
      IFileOpenDialog_SetFolder(dialog, folder);
      IShellItem_Release(folder);
    }
  }
  PWSTR path = NULL;
  if (SUCCEEDED(IFileOpenDialog_Show(dialog, (HWND)owner))) {
    IShellItem *chosen = NULL;
    if (SUCCEEDED(IFileOpenDialog_GetResult(dialog, &chosen))) {
      IShellItem_GetDisplayName(chosen, SIGDN_FILESYSPATH, &path);
      IShellItem_Release(chosen);
    }
  }
  IFileOpenDialog_Release(dialog);
  return (uint16_t *)path;
}

uint16_t *polyvibe_choose_destination(void *owner, const uint16_t *title, const uint16_t *button,
                                      const uint16_t *name, const uint16_t *kind,
                                      const uint16_t *extension) {
  IFileSaveDialog *dialog = NULL;
  if (FAILED(CoCreateInstance(&CLSID_FileSaveDialog, NULL, CLSCTX_INPROC_SERVER,
                              &IID_IFileSaveDialog, (void **)&dialog)))
    return NULL;
  DWORD options = 0;
  IFileSaveDialog_GetOptions(dialog, &options);
  IFileSaveDialog_SetOptions(dialog, options | FOS_FORCEFILESYSTEM | FOS_OVERWRITEPROMPT);
  IFileSaveDialog_SetTitle(dialog, (LPCWSTR)title);
  IFileSaveDialog_SetOkButtonLabel(dialog, (LPCWSTR)button);
  WCHAR pattern[16] = L"*.";
  wcsncat_s(pattern, 16, (LPCWSTR)extension, _TRUNCATE);
  COMDLG_FILTERSPEC type = {(LPCWSTR)kind, pattern};
  IFileSaveDialog_SetFileTypes(dialog, 1, &type);
  IFileSaveDialog_SetDefaultExtension(dialog, (LPCWSTR)extension);
  IFileSaveDialog_SetFileName(dialog, (LPCWSTR)name);
  PWSTR path = NULL;
  if (SUCCEEDED(IFileSaveDialog_Show(dialog, (HWND)owner))) {
    IShellItem *chosen = NULL;
    if (SUCCEEDED(IFileSaveDialog_GetResult(dialog, &chosen))) {
      IShellItem_GetDisplayName(chosen, SIGDN_FILESYSPATH, &path);
      IShellItem_Release(chosen);
    }
  }
  IFileSaveDialog_Release(dialog);
  return (uint16_t *)path;
}

void polyvibe_folder_free(uint16_t *path) { CoTaskMemFree(path); }
