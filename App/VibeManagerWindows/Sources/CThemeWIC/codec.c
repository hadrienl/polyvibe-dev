#define COBJMACROS
#include <windows.h>
#include <wincodec.h>
#include <stdlib.h>
#include "CThemeWIC.h"

#define CHECK(call) do { if (FAILED(call)) goto done; } while (0)
#define RELEASE(object) do { if (object) IUnknown_Release((IUnknown *)(object)); } while (0)

int polyvibe_encode_image(const unsigned char *data, size_t count, int maximum_side,
                        size_t maximum_pixels, int png, char **output, size_t *length) {
    if (!data || !count || count > MAXDWORD || maximum_side <= 0) return 1;
    HRESULT apartment = CoInitializeEx(NULL, COINIT_MULTITHREADED);
    if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) return 1;
    IWICImagingFactory *factory = NULL;
    IWICStream *input = NULL;
    IWICBitmapDecoder *decoder = NULL;
    IWICBitmapFrameDecode *frame = NULL;
    IWICBitmapScaler *scaler = NULL;
    IWICFormatConverter *converter = NULL;
    IWICBitmapEncoder *encoder = NULL;
    IWICBitmapFrameEncode *jpeg = NULL;
    IStream *stream = NULL;
    int status = 1;
    CHECK(CoCreateInstance(&CLSID_WICImagingFactory, NULL, CLSCTX_INPROC_SERVER,
                           &IID_IWICImagingFactory, (void **)&factory));
    CHECK(IWICImagingFactory_CreateStream(factory, &input));
    CHECK(IWICStream_InitializeFromMemory(input, (BYTE *)data, (DWORD)count));
    CHECK(IWICImagingFactory_CreateDecoderFromStream(factory, (IStream *)input, NULL,
                                                     WICDecodeMetadataCacheOnDemand, &decoder));
    CHECK(IWICBitmapDecoder_GetFrame(decoder, 0, &frame));
    UINT width, height;
    CHECK(IWICBitmapFrameDecode_GetSize(frame, &width, &height));
    if (!width || !height) goto done;
    if (width > maximum_pixels / height) { status = 2; goto done; }
    UINT longest = max(width, height);
    if (longest > (UINT)maximum_side) {
        width = (UINT)max(1, (UINT64)width * maximum_side / longest);
        height = (UINT)max(1, (UINT64)height * maximum_side / longest);
    }
    CHECK(IWICImagingFactory_CreateBitmapScaler(factory, &scaler));
    CHECK(IWICBitmapScaler_Initialize(scaler, (IWICBitmapSource *)frame, width, height,
                                      WICBitmapInterpolationModeFant));
    CHECK(IWICImagingFactory_CreateFormatConverter(factory, &converter));
    CHECK(IWICFormatConverter_Initialize(converter, (IWICBitmapSource *)scaler,
          png ? &GUID_WICPixelFormat32bppBGRA : &GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, NULL, 0, WICBitmapPaletteTypeCustom));
    CHECK(CreateStreamOnHGlobal(NULL, TRUE, &stream));
    CHECK(IWICImagingFactory_CreateEncoder(factory, png ? &GUID_ContainerFormatPng : &GUID_ContainerFormatJpeg, NULL, &encoder));
    CHECK(IWICBitmapEncoder_Initialize(encoder, stream, WICBitmapEncoderNoCache));
    CHECK(IWICBitmapEncoder_CreateNewFrame(encoder, &jpeg, NULL));
    CHECK(IWICBitmapFrameEncode_Initialize(jpeg, NULL));
    CHECK(IWICBitmapFrameEncode_SetSize(jpeg, width, height));
    WICPixelFormatGUID format = png ? GUID_WICPixelFormat32bppBGRA : GUID_WICPixelFormat24bppBGR;
    CHECK(IWICBitmapFrameEncode_SetPixelFormat(jpeg, &format));
    CHECK(IWICBitmapFrameEncode_WriteSource(jpeg, (IWICBitmapSource *)converter, NULL));
    status = 3;
    CHECK(IWICBitmapFrameEncode_Commit(jpeg));
    CHECK(IWICBitmapEncoder_Commit(encoder));
    STATSTG stat;
    CHECK(IStream_Stat(stream, &stat, STATFLAG_NONAME));
    if (!stat.cbSize.QuadPart || stat.cbSize.HighPart) goto done;
    LARGE_INTEGER start = {0};
    CHECK(IStream_Seek(stream, start, STREAM_SEEK_SET, NULL));
    *output = malloc(stat.cbSize.LowPart);
    if (!*output) goto done;
    ULONG read = 0;
    CHECK(IStream_Read(stream, *output, stat.cbSize.LowPart, &read));
    if (read != stat.cbSize.LowPart) goto done;
    *length = read;
    status = 0;
done:
    RELEASE(jpeg); RELEASE(encoder); RELEASE(stream); RELEASE(converter);
    RELEASE(scaler); RELEASE(frame); RELEASE(decoder); RELEASE(input); RELEASE(factory);
    if (SUCCEEDED(apartment)) CoUninitialize();
    return status;
}

void polyvibe_free_theme_image(char *output) { free(output); }
