#define COBJMACROS
#define INITGUID
#include "CSystemNotification.h"
#include <windows.h>
#include <commctrl.h>
#include <shobjidl.h>
#include <wchar.h>

// Drawn four times larger, then brought down: GDI draws neither smooth edges nor transparency.
enum { SCALE = 4 };

static HICON draw(int count) {
  const int size = GetSystemMetrics(SM_CXSMICON);
  const int large = size * SCALE;
  BITMAPINFO info = {0};
  info.bmiHeader.biSize = sizeof info.bmiHeader;
  info.bmiHeader.biWidth = large;
  info.bmiHeader.biHeight = -large;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  DWORD *drawn = NULL, *pixels = NULL;
  HDC context = CreateCompatibleDC(NULL);
  HBITMAP canvas = CreateDIBSection(context, &info, DIB_RGB_COLORS, (void **)&drawn, NULL, 0);
  info.bmiHeader.biWidth = size;
  info.bmiHeader.biHeight = -size;
  HBITMAP color = CreateDIBSection(context, &info, DIB_RGB_COLORS, (void **)&pixels, NULL, 0);
  HBITMAP mask = CreateBitmap(size, size, 1, 1, NULL);
  HICON icon = NULL;
  if (canvas && color && mask) {
    RECT all = {0, 0, large, large};
    HGDIOBJ previous = SelectObject(context, canvas);
    HBRUSH red = CreateSolidBrush(RGB(196, 43, 28));
    FillRect(context, &all, red);
    DeleteObject(red);
    HFONT font = CreateFontW(-large * (count > 9 ? 60 : 75) / 100, 0, 0, 0, FW_BOLD, FALSE, FALSE,
                             FALSE, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
                             ANTIALIASED_QUALITY, DEFAULT_PITCH, L"Segoe UI");
    HGDIOBJ usual = SelectObject(context, font);
    SetBkMode(context, TRANSPARENT);
    SetTextColor(context, RGB(255, 255, 255));
    wchar_t text[3] = {(wchar_t)(L'0' + (count > 9 ? 9 : count)), count > 9 ? L'+' : 0, 0};
    DrawTextW(context, text, -1, &all, DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_NOCLIP);
    GdiFlush();
    for (int y = 0; y < size; y++) {
      for (int x = 0; x < size; x++) {
        unsigned r = 0, g = 0, b = 0, inside = 0;
        for (int j = y * SCALE; j < (y + 1) * SCALE; j++) {
          for (int i = x * SCALE; i < (x + 1) * SCALE; i++) {
            const DWORD pixel = drawn[j * large + i];
            r += (pixel >> 16) & 255;
            g += (pixel >> 8) & 255;
            b += pixel & 255;
            const int dx = 2 * i + 1 - large, dy = 2 * j + 1 - large;
            inside += dx * dx + dy * dy <= large * large;
          }
        }
        const unsigned count_of = SCALE * SCALE;
        pixels[y * size + x] = (inside * 255 / count_of) << 24 | (r / count_of) << 16 |
                               (g / count_of) << 8 | b / count_of;
      }
    }
    SelectObject(context, usual);
    DeleteObject(font);
    SelectObject(context, previous);
    ICONINFO parts = {TRUE, 0, 0, mask, color};
    icon = CreateIconIndirect(&parts);
  }
  if (mask) DeleteObject(mask);
  if (color) DeleteObject(color);
  if (canvas) DeleteObject(canvas);
  DeleteDC(context);
  return icon;
}

static int shown;
static wchar_t shown_description[256];

static void apply(HWND window) {
  static ITaskbarList3 *taskbar = NULL;
  if (!taskbar) {
    if (FAILED(CoCreateInstance(&CLSID_TaskbarList, NULL, CLSCTX_INPROC_SERVER,
                                &IID_ITaskbarList3, (void **)&taskbar)))
      return;
    ITaskbarList3_HrInit(taskbar);
  }
  HICON icon = shown > 0 ? draw(shown) : NULL;
  ITaskbarList3_SetOverlayIcon(taskbar, window, icon, shown_description);
  if (icon) DestroyIcon(icon);
}

// The button is made after the window, and made again when Explorer starts again: without a badge.
static LRESULT CALLBACK watch(HWND window, UINT message, WPARAM wide, LPARAM extra, UINT_PTR id,
                              DWORD_PTR created) {
  (void)id;
  const LRESULT result = DefSubclassProc(window, message, wide, extra);
  if (message == (UINT)created) apply(window);
  return result;
}

void polyvibe_badge_set(void *window, int count, const wchar_t *description) {
  static BOOL is_watched = FALSE;
  if (!is_watched) {
    is_watched = SetWindowSubclass((HWND)window, watch, 1,
                                   RegisterWindowMessageW(L"TaskbarButtonCreated"));
  }
  shown = count;
  wcsncpy_s(shown_description, 256, description, _TRUNCATE);
  apply((HWND)window);
}
