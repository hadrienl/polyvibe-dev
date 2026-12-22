#include "CComposerClipboard.h"
#include <windows.h>
#include <string.h>

uint8_t *polyvibe_clipboard_bitmap(size_t *length) {
  *length = 0;
  if (!IsClipboardFormatAvailable(CF_BITMAP) || !OpenClipboard(NULL)) return NULL;
  HBITMAP image = GetClipboardData(CF_BITMAP);
  BITMAP bitmap;
  uint8_t *result = NULL;
  if (image && GetObjectW(image, sizeof(bitmap), &bitmap) && bitmap.bmWidth > 0 && bitmap.bmHeight > 0) {
    uint64_t pixels = (uint64_t)bitmap.bmWidth * bitmap.bmHeight * 4;
    DWORD offset = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
    if (pixels <= UINT32_MAX - offset) {
      BITMAPFILEHEADER file = {0x4d42, (DWORD)pixels + offset, 0, 0, offset};
      BITMAPINFO info = {0};
      info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
      info.bmiHeader.biWidth = bitmap.bmWidth;
      info.bmiHeader.biHeight = bitmap.bmHeight;
      info.bmiHeader.biPlanes = 1;
      info.bmiHeader.biBitCount = 32;
      info.bmiHeader.biCompression = BI_RGB;
      result = malloc(file.bfSize);
      HDC dc = GetDC(NULL);
      if (result && dc && GetDIBits(dc, image, 0, bitmap.bmHeight, result + offset, &info, DIB_RGB_COLORS) == bitmap.bmHeight) {
        memcpy(result, &file, sizeof(file));
        memcpy(result + sizeof(file), &info.bmiHeader, sizeof(info.bmiHeader));
        *length = file.bfSize;
      } else {
        free(result);
        result = NULL;
      }
      if (dc) ReleaseDC(NULL, dc);
    }
  }
  CloseClipboard();
  return result;
}
