// Reading the words on a capture with Windows' on-device text recognition
// (Windows.Media.Ocr), the twin of the Mac's Vision text request. Through the
// raw WinRT ABI, waiting on the async result by polling, like the rest of the shim.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <stdio.h>
#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <wrl/client.h>
#include <windows.media.ocr.h>
#include <windows.graphics.imaging.h>
#include <windows.foundation.h>
#include <string.h>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;
namespace WMO = ABI::Windows::Media::Ocr;
namespace WGI = ABI::Windows::Graphics::Imaging;
namespace WF = ABI::Windows::Foundation;

// IMemoryBufferByteAccess isn't in the ABI headers (it's in MemoryBuffer.h, C++/WinRT only).
MIDL_INTERFACE("5b0d3235-4dba-4d44-865e-8f1d0e4fd04d")
IMemoryBufferByteAccess : public IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetBuffer(BYTE **value, UINT32 *capacity) = 0;
};

static HRESULT factory(const wchar_t *cls, REFIID iid, void **out) {
    HSTRING_HEADER header;
    HSTRING name;
    HRESULT hr = WindowsCreateStringReference(cls, (UINT32)wcslen(cls), &header, &name);
    if (FAILED(hr)) return hr;
    return RoGetActivationFactory(name, iid, out);
}

/// Waits for an async operation, up to `ms`.
static HRESULT finish(IInspectable *op, DWORD ms) {
    ComPtr<WF::IAsyncInfo> info;
    HRESULT hr = op->QueryInterface(IID_PPV_ARGS(&info));
    if (FAILED(hr)) return hr;
    ULONGLONG until = GetTickCount64() + ms;
    for (;;) {
        AsyncStatus status;
        if (FAILED(hr = info->get_Status(&status))) return hr;
        if (status == AsyncStatus::Completed) return S_OK;
        if (status != AsyncStatus::Started) { HRESULT e = E_FAIL; info->get_ErrorCode(&e); return FAILED(e) ? e : E_FAIL; }
        if (GetTickCount64() > until) { info->Cancel(); return HRESULT_FROM_WIN32(ERROR_TIMEOUT); }
        Sleep(15);
    }
}

/// Recognises the words in `image`; `k` is how much it was scaled down to fit the recogniser.
static HRESULT recognise(const NWImage *image, ComPtr<WMO::IOcrResult> &result, double &k) {
    k = 1;
    if (!image || !image->pixels) return E_INVALIDARG;
    HRESULT init = RoInitialize(RO_INIT_MULTITHREADED);
    (void)init;   // S_FALSE or RPC_E_CHANGED_MODE: already set up on this thread, which is fine

    ComPtr<WMO::IOcrEngineStatics> statics;
    HRESULT hr = factory(RuntimeClass_Windows_Media_Ocr_OcrEngine, IID_PPV_ARGS(&statics));
    if (FAILED(hr)) return hr;
    ComPtr<WMO::IOcrEngine> engine;
    if (FAILED(hr = statics->TryCreateFromUserProfileLanguages(&engine))) return hr;
    if (!engine) return E_NOTIMPL;   // no recognition language installed

    // The recogniser has a size limit (OcrEngine.MaxImageDimension, 2600 px today).
    UINT32 most = 0;
    statics->get_MaxImageDimension(&most);
    NWImage scaled = {};
    const NWImage *src = image;
    int32_t longest = image->width > image->height ? image->width : image->height;
    if (most > 0 && longest > (int32_t)most) {
        k = (double)most / longest;
        if (FAILED(hr = nw_scale(image, (int32_t)(image->width * k), (int32_t)(image->height * k), &scaled))) return hr;
        src = &scaled;
    }

    ComPtr<WGI::ISoftwareBitmapFactory> bitmaps;
    ComPtr<WGI::ISoftwareBitmap> bitmap;
    hr = factory(RuntimeClass_Windows_Graphics_Imaging_SoftwareBitmap, IID_PPV_ARGS(&bitmaps));
    if (SUCCEEDED(hr)) hr = bitmaps->Create(WGI::BitmapPixelFormat_Bgra8, src->width, src->height, &bitmap);
    if (SUCCEEDED(hr)) {
        ComPtr<WGI::IBitmapBuffer> buffer;
        ComPtr<WF::IMemoryBuffer> memory;
        ComPtr<WF::IMemoryBufferReference> reference;
        ComPtr<IMemoryBufferByteAccess> bytes;
        BYTE *data = nullptr;
        UINT32 size = 0;
        WGI::BitmapPlaneDescription plane = {};
        hr = bitmap->LockBuffer(WGI::BitmapBufferAccessMode_Write, &buffer);
        if (SUCCEEDED(hr)) hr = buffer->GetPlaneDescription(0, &plane);
        if (SUCCEEDED(hr)) hr = buffer.As(&memory);
        if (SUCCEEDED(hr)) hr = memory->CreateReference(&reference);
        if (SUCCEEDED(hr)) hr = reference.As(&bytes);
        if (SUCCEEDED(hr)) hr = bytes->GetBuffer(&data, &size);
        if (SUCCEEDED(hr)) {
            for (int32_t y = 0; y < src->height; y++) {
                if ((UINT32)(plane.StartIndex + (y + 1) * plane.Stride) > size) break;
                memcpy(data + plane.StartIndex + y * plane.Stride, src->pixels + y * src->stride, (size_t)src->width * 4);
            }
        }
        // The reference and the lock are released here, before recognising.
    }
    if (scaled.pixels) nw_image_free(&scaled);
    if (FAILED(hr)) return hr;

    ComPtr<WF::IAsyncOperation<WMO::OcrResult *>> op;
    if (FAILED(hr = engine->RecognizeAsync(bitmap.Get(), &op))) return hr;
    if (FAILED(hr = finish(op.Get(), 4000))) return hr;
    return op->GetResults(&result);
}

extern "C" int32_t nw_ocr(const NWImage *image, uint16_t *out, int32_t capacity) {
    if (!image || !image->pixels || !out || capacity <= 0) return E_INVALIDARG;
    out[0] = 0;
    ComPtr<WMO::IOcrResult> result;
    double k = 1;
    HRESULT hr = recognise(image, result, k);
    if (FAILED(hr)) return hr;


    // One line of text per recognised line, so a match never spans two lines.
    ComPtr<WF::Collections::IVectorView<WMO::OcrLine *>> lines;
    if (FAILED(hr = result->get_Lines(&lines))) return hr;
    UINT32 count = 0;
    lines->get_Size(&count);
    int32_t at = 0;
    for (UINT32 i = 0; i < count; i++) {
        ComPtr<WMO::IOcrLine> line;
        HSTRING text = nullptr;
        if (FAILED(lines->GetAt(i, &line)) || FAILED(line->get_Text(&text))) continue;
        UINT32 n = 0;
        const wchar_t *chars = WindowsGetStringRawBuffer(text, &n);
        for (UINT32 j = 0; j < n && at < capacity - 2; j++) out[at++] = (uint16_t)chars[j];
        if (at < capacity - 1) out[at++] = L'\n';
        WindowsDeleteString(text);
    }
    out[at] = 0;
    return S_OK;
}

extern "C" int32_t nw_ocr_words(const NWImage *image, uint16_t *out, int32_t capacity) {
    if (!image || !image->pixels || !out || capacity <= 0) return E_INVALIDARG;
    out[0] = 0;
    ComPtr<WMO::IOcrResult> result;
    double k = 1;
    HRESULT hr = recognise(image, result, k);
    if (FAILED(hr)) return hr;
    ComPtr<WF::Collections::IVectorView<WMO::OcrLine *>> lines;
    if (FAILED(hr = result->get_Lines(&lines))) return hr;
    UINT32 count = 0;
    lines->get_Size(&count);
    int32_t at = 0;
    for (UINT32 i = 0; i < count; i++) {
        ComPtr<WMO::IOcrLine> line;
        ComPtr<WF::Collections::IVectorView<WMO::OcrWord *>> words;
        if (FAILED(lines->GetAt(i, &line)) || FAILED(line->get_Words(&words))) continue;
        UINT32 nw = 0;
        words->get_Size(&nw);
        for (UINT32 j = 0; j < nw; j++) {
            ComPtr<WMO::IOcrWord> word;
            HSTRING text = nullptr;
            WF::Rect r = {};
            if (FAILED(words->GetAt(j, &word)) || FAILED(word->get_Text(&text)) || FAILED(word->get_BoundingRect(&r))) continue;
            wchar_t head[96];
            int len = swprintf(head, 96, L"%u %d %d %d %d ", i, (int)(r.X / k), (int)(r.Y / k), (int)(r.Width / k + 0.5), (int)(r.Height / k + 0.5));
            UINT32 n = 0;
            const wchar_t *chars = WindowsGetStringRawBuffer(text, &n);
            if (at + len + (int32_t)n + 2 >= capacity) { WindowsDeleteString(text); out[at] = 0; return S_OK; }
            for (int c = 0; c < len; c++) out[at++] = (uint16_t)head[c];
            for (UINT32 c = 0; c < n; c++) out[at++] = (uint16_t)chars[c];
            out[at++] = L'\n';
            WindowsDeleteString(text);
        }
    }
    out[at] = 0;
    return S_OK;
}
