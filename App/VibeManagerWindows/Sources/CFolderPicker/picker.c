#define COBJMACROS
#define INITGUID
#include "CFolderPicker.h"
#include <windows.h>
#include <shobjidl.h>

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

void polyvibe_folder_free(uint16_t *path) { CoTaskMemFree(path); }
