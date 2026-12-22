#include "CSystemNotification.h"
#include <windows.h>
#include <shellapi.h>

enum { ICON = 1, ICON_MESSAGE = WM_APP + 1, REMOVAL = 1 };

static NOTIFYICONDATAW icon_of(HWND window) {
  NOTIFYICONDATAW icon = {0};
  icon.cbSize = sizeof icon;
  icon.hWnd = window;
  icon.uID = ICON;
  return icon;
}

static void remove_icon(HWND window) {
  NOTIFYICONDATAW icon = icon_of(window);
  KillTimer(window, REMOVAL);
  Shell_NotifyIconW(NIM_DELETE, &icon);
}

// The application's window: the first visible one of this thread with a title.
static BOOL CALLBACK present(HWND window, LPARAM unused) {
  (void)unused;
  if (!IsWindowVisible(window) || GetWindowTextLengthW(window) == 0) return TRUE;
  if (IsIconic(window)) ShowWindow(window, SW_RESTORE);
  SetForegroundWindow(window);
  return FALSE;
}

static LRESULT CALLBACK procedure(HWND window, UINT message, WPARAM wide, LPARAM low) {
  if (message == WM_TIMER && wide == REMOVAL) {
    remove_icon(window);
    return 0;
  }
  if (message == ICON_MESSAGE) {
    if (low == NIN_BALLOONUSERCLICK || low == WM_LBUTTONUP) {
      EnumThreadWindows(GetCurrentThreadId(), present, 0);
      remove_icon(window);
    }
    return 0;
  }
  return DefWindowProcW(window, message, wide, low);
}

void polyvibe_notify(const wchar_t *title, const wchar_t *text) {
  static HWND window = NULL;
  if (!window) {
    WNDCLASSW class = {0};
    class.lpfnWndProc = procedure;
    class.hInstance = GetModuleHandleW(NULL);
    class.lpszClassName = L"PolyvibeNotification";
    RegisterClassW(&class);
    window = CreateWindowExW(0, class.lpszClassName, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL,
                             class.hInstance, NULL);
    if (!window) return;
  }
  remove_icon(window);
  NOTIFYICONDATAW icon = icon_of(window);
  icon.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_INFO;
  icon.uCallbackMessage = ICON_MESSAGE;
  icon.hIcon = LoadIconW(NULL, (LPCWSTR)IDI_INFORMATION);
  icon.dwInfoFlags = NIIF_INFO | NIIF_RESPECT_QUIET_TIME;
  lstrcpynW(icon.szTip, L"Polyvibe", ARRAYSIZE(icon.szTip));
  lstrcpynW(icon.szInfoTitle, title, ARRAYSIZE(icon.szInfoTitle));
  lstrcpynW(icon.szInfo, text, ARRAYSIZE(icon.szInfo));
  if (Shell_NotifyIconW(NIM_ADD, &icon)) SetTimer(window, REMOVAL, 30000, NULL);
}
