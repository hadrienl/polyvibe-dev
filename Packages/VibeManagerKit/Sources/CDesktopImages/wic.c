#ifdef _WIN32

#define COBJMACROS
#include "CDesktopImages.h"

#include <windows.h>

#include <limits.h>
#include <stdlib.h>
#include <wincodec.h>

#define CHECK(call)             \
  do {                          \
    if (FAILED(call)) goto done; \
  } while (0)
#define RELEASE(object)                                    \
  do {                                                     \
    if (object) IUnknown_Release((IUnknown *)(object));    \
  } while (0)

// COM for the length of a call, whichever thread makes it. A thread of another apartment — the
// window's — keeps its own, and is not left either.
typedef struct {
  BOOL usable;
  BOOL entered;
} Apartment;

static Apartment enter(void) {
  HRESULT result = CoInitializeEx(NULL, COINIT_MULTITHREADED);
  Apartment apartment = {SUCCEEDED(result) || result == RPC_E_CHANGED_MODE, SUCCEEDED(result)};
  return apartment;
}

static void leave(Apartment apartment) {
  if (apartment.entered) CoUninitialize();
}

typedef struct {
  IWICImagingFactory *factory;
  IWICStream *input;
  IWICBitmapDecoder *decoder;
  IWICBitmapFrameDecode *frame;
  UINT width;
  UINT height;
} Reading;

static void close_reading(Reading *reading) {
  RELEASE(reading->frame);
  RELEASE(reading->decoder);
  RELEASE(reading->input);
  RELEASE(reading->factory);
}

// Opens the first frame of a PNG or a JPEG and reads its size: WIC decodes no pixel before
// `CopyPixels`.
static BOOL open_reading(Reading *reading, const uint8_t *data, size_t count) {
  BOOL opened = FALSE;
  if (!data || !count || count > MAXDWORD) return FALSE;
  CHECK(CoCreateInstance(
      &CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory,
      (void **)&reading->factory));
  CHECK(IWICImagingFactory_CreateStream(reading->factory, &reading->input));
  CHECK(IWICStream_InitializeFromMemory(reading->input, (BYTE *)data, (DWORD)count));
  CHECK(IWICImagingFactory_CreateDecoderFromStream(
      reading->factory, (IStream *)reading->input, NULL, WICDecodeMetadataCacheOnDemand,
      &reading->decoder));
  GUID container;
  CHECK(IWICBitmapDecoder_GetContainerFormat(reading->decoder, &container));
  if (!IsEqualGUID(&container, &GUID_ContainerFormatPng) &&
      !IsEqualGUID(&container, &GUID_ContainerFormatJpeg)) {
    goto done;
  }
  CHECK(IWICBitmapDecoder_GetFrame(reading->decoder, 0, &reading->frame));
  CHECK(IWICBitmapFrameDecode_GetSize(reading->frame, &reading->width, &reading->height));
  opened = reading->width > 0 && reading->height > 0 && reading->width <= INT_MAX &&
           reading->height <= INT_MAX;
done:
  return opened;
}

int vibe_image_size(const uint8_t *data, size_t count, int *width, int *height) {
  Apartment apartment = enter();
  if (!apartment.usable) return VIBE_IMAGE_UNREADABLE;
  Reading reading = {0};
  int status = VIBE_IMAGE_UNREADABLE;
  if (open_reading(&reading, data, count)) {
    *width = (int)reading.width;
    *height = (int)reading.height;
    status = VIBE_IMAGE_OK;
  }
  close_reading(&reading);
  leave(apartment);
  return status;
}

int vibe_image_decode(const uint8_t *data, size_t count, int width, int height, uint8_t *rgba) {
  if (width <= 0 || height <= 0 || !rgba) return VIBE_IMAGE_UNREADABLE;
  Apartment apartment = enter();
  if (!apartment.usable) return VIBE_IMAGE_UNREADABLE;
  Reading reading = {0};
  IWICFormatConverter *converter = NULL;
  int status = VIBE_IMAGE_UNREADABLE;
  if (!open_reading(&reading, data, count) || reading.width != (UINT)width ||
      reading.height != (UINT)height) {
    goto done;
  }
  CHECK(IWICImagingFactory_CreateFormatConverter(reading.factory, &converter));
  CHECK(IWICFormatConverter_Initialize(
      converter, (IWICBitmapSource *)reading.frame, &GUID_WICPixelFormat32bppRGBA,
      WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom));
  // A band of rows at a time: `CopyPixels` counts its buffer's bytes on 32 bits.
  UINT stride = (UINT)width * 4;
  for (int y = 0; y < height; y += 256) {
    WICRect band = {0, y, width, min(256, height - y)};
    CHECK(IWICFormatConverter_CopyPixels(
        converter, &band, stride, stride * (UINT)band.Height,
        rgba + (size_t)y * (size_t)stride));
  }
  status = VIBE_IMAGE_OK;
done:
  RELEASE(converter);
  close_reading(&reading);
  leave(apartment);
  return status;
}

int vibe_image_encode_png(
    const uint8_t *rgba, int width, int height, uint8_t **png, size_t *count) {
  if (!rgba || width <= 0 || height <= 0) return VIBE_IMAGE_UNREADABLE;
  UINT64 bytes = (UINT64)width * 4 * (UINT64)height;
  if (bytes > MAXDWORD) return VIBE_IMAGE_UNREADABLE;
  Apartment apartment = enter();
  if (!apartment.usable) return VIBE_IMAGE_UNREADABLE;
  IWICImagingFactory *factory = NULL;
  IWICBitmap *bitmap = NULL;
  IWICFormatConverter *converter = NULL;
  IWICBitmapEncoder *encoder = NULL;
  IWICBitmapFrameEncode *frame = NULL;
  IStream *stream = NULL;
  int status = VIBE_IMAGE_UNREADABLE;
  CHECK(CoCreateInstance(
      &CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER, &IID_IWICImagingFactory,
      (void **)&factory));
  CHECK(IWICImagingFactory_CreateBitmapFromMemory(
      factory, (UINT)width, (UINT)height, &GUID_WICPixelFormat32bppRGBA, (UINT)width * 4,
      (UINT)bytes, (BYTE *)rgba, &bitmap));
  // The PNG encoder takes BGRA.
  CHECK(IWICImagingFactory_CreateFormatConverter(factory, &converter));
  CHECK(IWICFormatConverter_Initialize(
      converter, (IWICBitmapSource *)bitmap, &GUID_WICPixelFormat32bppBGRA,
      WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom));
  CHECK(CreateStreamOnHGlobal(NULL, TRUE, &stream));
  CHECK(IWICImagingFactory_CreateEncoder(factory, &GUID_ContainerFormatPng, NULL, &encoder));
  CHECK(IWICBitmapEncoder_Initialize(encoder, stream, WICBitmapEncoderNoCache));
  CHECK(IWICBitmapEncoder_CreateNewFrame(encoder, &frame, NULL));
  CHECK(IWICBitmapFrameEncode_Initialize(frame, NULL));
  CHECK(IWICBitmapFrameEncode_SetSize(frame, (UINT)width, (UINT)height));
  WICPixelFormatGUID format = GUID_WICPixelFormat32bppBGRA;
  CHECK(IWICBitmapFrameEncode_SetPixelFormat(frame, &format));
  CHECK(IWICBitmapFrameEncode_WriteSource(frame, (IWICBitmapSource *)converter, NULL));
  CHECK(IWICBitmapFrameEncode_Commit(frame));
  CHECK(IWICBitmapEncoder_Commit(encoder));
  STATSTG written;
  CHECK(IStream_Stat(stream, &written, STATFLAG_NONAME));
  if (!written.cbSize.LowPart || written.cbSize.HighPart) goto done;
  LARGE_INTEGER start = {0};
  CHECK(IStream_Seek(stream, start, STREAM_SEEK_SET, NULL));
  uint8_t *output = malloc(written.cbSize.LowPart);
  if (!output) goto done;
  ULONG read = 0;
  if (FAILED(IStream_Read(stream, output, written.cbSize.LowPart, &read)) ||
      read != written.cbSize.LowPart) {
    free(output);
    goto done;
  }
  *png = output;
  *count = read;
  status = VIBE_IMAGE_OK;
done:
  RELEASE(frame);
  RELEASE(encoder);
  RELEASE(stream);
  RELEASE(converter);
  RELEASE(bitmap);
  RELEASE(factory);
  leave(apartment);
  return status;
}

void vibe_image_free(uint8_t *png) { free(png); }

#endif
