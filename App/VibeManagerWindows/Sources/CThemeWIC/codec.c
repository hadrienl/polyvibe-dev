#define COBJMACROS
#include <windows.h>
#include <wincodec.h>
#include <stdlib.h>
#include "CThemeWIC.h"

#define CHECK(call) do { if (FAILED(call)) goto done; } while (0)
#define RELEASE(object) do { if (object) IUnknown_Release((IUnknown *)(object)); } while (0)

static WICBitmapTransformOptions frame_orientation(IWICBitmapFrameDecode *frame) {
    IWICMetadataQueryReader *reader = NULL;
    if (FAILED(IWICBitmapFrameDecode_GetMetadataQueryReader(frame, &reader))) {
        return WICBitmapTransformRotate0;
    }
    PROPVARIANT value = {0};
    HRESULT found = IWICMetadataQueryReader_GetMetadataByName(reader, L"/app1/ifd/{ushort=274}", &value);
    if (FAILED(found)) {
        PropVariantClear(&value);
        found = IWICMetadataQueryReader_GetMetadataByName(reader, L"/ifd/{ushort=274}", &value);
    }
    unsigned orientation = SUCCEEDED(found) && value.vt == VT_UI2 ? value.uiVal : 1;
    PropVariantClear(&value);
    IWICMetadataQueryReader_Release(reader);
    static const WICBitmapTransformOptions transforms[] = {
        WICBitmapTransformRotate0, WICBitmapTransformRotate0, WICBitmapTransformFlipHorizontal,
        WICBitmapTransformRotate180, WICBitmapTransformFlipVertical,
        WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal, WICBitmapTransformRotate90,
        WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal, WICBitmapTransformRotate270
    };
    return orientation <= 8 ? transforms[orientation] : WICBitmapTransformRotate0;
}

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
    IWICBitmapFlipRotator *rotator = NULL;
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
    // An icon file holds its sizes as frames, the smallest often first: the largest is drawn, as
    // gdk-pixbuf's loader picks it.
    GUID container;
    UINT frames = 0;
    if (SUCCEEDED(IWICBitmapDecoder_GetContainerFormat(decoder, &container))
        && IsEqualGUID(&container, &GUID_ContainerFormatIco)
        && SUCCEEDED(IWICBitmapDecoder_GetFrameCount(decoder, &frames))) {
        for (UINT index = 1; index < frames && index < 64; index++) {
            IWICBitmapFrameDecode *other = NULL;
            UINT otherWidth, otherHeight;
            if (FAILED(IWICBitmapDecoder_GetFrame(decoder, index, &other))) break;
            if (SUCCEEDED(IWICBitmapFrameDecode_GetSize(other, &otherWidth, &otherHeight))
                && (UINT64)otherWidth * otherHeight > (UINT64)width * height) {
                RELEASE(frame);
                frame = other;
                width = otherWidth;
                height = otherHeight;
            } else {
                RELEASE(other);
            }
        }
    }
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
    IWICBitmapSource *source = (IWICBitmapSource *)scaler;
    WICBitmapTransformOptions orientation = frame_orientation(frame);
    if (orientation != WICBitmapTransformRotate0) {
        CHECK(IWICImagingFactory_CreateBitmapFlipRotator(factory, &rotator));
        CHECK(IWICBitmapFlipRotator_Initialize(rotator, source, orientation));
        source = (IWICBitmapSource *)rotator;
        CHECK(IWICBitmapSource_GetSize(source, &width, &height));
    }
    CHECK(IWICImagingFactory_CreateFormatConverter(factory, &converter));
    CHECK(IWICFormatConverter_Initialize(converter, source,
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
    RELEASE(rotator); RELEASE(scaler); RELEASE(frame); RELEASE(decoder); RELEASE(input); RELEASE(factory);
    if (SUCCEEDED(apartment)) CoUninitialize();
    return status;
}

void polyvibe_free_theme_image(char *output) { free(output); }

static int CALLBACK found_family(const LOGFONTW *font, const TEXTMETRICW *metrics,
                                 DWORD type, LPARAM result) {
    *(int *)result = 1;
    return 0;
}

int polyvibe_has_font(const unsigned short *family) {
    LOGFONTW query = {0};
    if (!family || !*family || wcslen(family) >= LF_FACESIZE) return 0;
    wcscpy_s(query.lfFaceName, LF_FACESIZE, family);
    query.lfCharSet = DEFAULT_CHARSET;
    HDC dc = CreateCompatibleDC(NULL);
    if (!dc) return 0;
    int result = 0;
    EnumFontFamiliesExW(dc, &query, found_family, (LPARAM)&result, 0);
    DeleteDC(dc);
    return result;
}
