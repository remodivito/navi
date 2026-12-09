// Scaling a capture, and drawing the user's marks into it before it goes to
// Claude (Mark mode): numbered, in the user's magenta, as the Mac's Mark.burn.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <wincodec.h>
#include <d2d1.h>
#include <dwrite.h>
#include <wrl/client.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;

static ComPtr<IWICImagingFactory> wicFactory() {
    HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    (void)init;
    ComPtr<IWICImagingFactory> wic;
    CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));
    return wic;
}

extern "C" int32_t nw_scale(const NWImage *image, int32_t width, int32_t height, NWImage *out) {
    memset(out, 0, sizeof(*out));
    ComPtr<IWICImagingFactory> wic = wicFactory();
    if (!wic) return E_FAIL;
    ComPtr<IWICBitmap> bitmap;
    ComPtr<IWICBitmapScaler> scaler;
    HRESULT hr = wic->CreateBitmapFromMemory(image->width, image->height, GUID_WICPixelFormat32bppBGRA, image->stride,
                                             (UINT)image->stride * image->height, image->pixels, &bitmap);
    if (FAILED(hr)) return hr;
    if (FAILED(hr = wic->CreateBitmapScaler(&scaler))) return hr;
    if (FAILED(hr = scaler->Initialize(bitmap.Get(), width, height, WICBitmapInterpolationModeHighQualityCubic))) return hr;
    out->width = width;
    out->height = height;
    out->stride = width * 4;
    out->pixels = (uint8_t *)malloc((size_t)out->stride * height);
    if (!out->pixels) return E_OUTOFMEMORY;
    WICRect all = {0, 0, width, height};
    return scaler->CopyPixels(&all, out->stride, (UINT)out->stride * height, out->pixels);
}

extern "C" int32_t nw_burn(NWImage *image, const NWMarkDraw *marks, int32_t count, float lineWidth, float badgeRadius, NWColor ink) {
    ComPtr<IWICImagingFactory> wic = wicFactory();
    if (!wic) return E_FAIL;
    ComPtr<IWICBitmap> bitmap;
    HRESULT hr = wic->CreateBitmapFromMemory(image->width, image->height, GUID_WICPixelFormat32bppPBGRA, image->stride,
                                             (UINT)image->stride * image->height, image->pixels, &bitmap);
    if (FAILED(hr)) return hr;
    ComPtr<ID2D1Factory> d2d;
    ComPtr<IDWriteFactory> dwrite;
    ComPtr<ID2D1RenderTarget> rt;
    if (FAILED(hr = D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, d2d.GetAddressOf()))) return hr;
    if (FAILED(hr = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), (IUnknown **)dwrite.GetAddressOf()))) return hr;
    D2D1_RENDER_TARGET_PROPERTIES props = D2D1::RenderTargetProperties(D2D1_RENDER_TARGET_TYPE_SOFTWARE,
                                                                       D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
    if (FAILED(hr = d2d->CreateWicBitmapRenderTarget(bitmap.Get(), &props, &rt))) return hr;
    ComPtr<ID2D1SolidColorBrush> brush, white;
    ComPtr<ID2D1StrokeStyle> round;
    ComPtr<IDWriteTextFormat> numbers;
    rt->CreateSolidColorBrush(D2D1::ColorF(ink.r, ink.g, ink.b, ink.a), &brush);
    rt->CreateSolidColorBrush(D2D1::ColorF(1, 1, 1, 1), &white);
    d2d->CreateStrokeStyle(D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND),
                           nullptr, 0, &round);
    dwrite->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_BOLD, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                             badgeRadius * 1.2f, L"en-gb", &numbers);
    if (numbers) {
        numbers->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
        numbers->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
    }
    rt->BeginDraw();
    for (int i = 0; i < count; i++) {
        const NWMarkDraw &m = marks[i];
        switch (m.kind) {
        case 0: {   // ring
            D2D1_ELLIPSE e = D2D1::Ellipse(D2D1::Point2F((m.left + m.right) / 2, (m.top + m.bottom) / 2),
                                           (m.right - m.left) / 2, (m.bottom - m.top) / 2);
            rt->DrawEllipse(e, brush.Get(), lineWidth, round.Get());
            break;
        }
        case 4: {   // scribble: its rounded box
            rt->DrawRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(m.left, m.top, m.right, m.bottom), 8, 8), brush.Get(), lineWidth, round.Get());
            break;
        }
        case 1:     // underline
        case 2: {   // arrow
            rt->DrawLine(D2D1::Point2F(m.x0, m.y0), D2D1::Point2F(m.x1, m.y1), brush.Get(), lineWidth, round.Get());
            if (m.kind == 2) {
                float a = atan2f(m.y1 - m.y0, m.x1 - m.x0), len = 14;
                rt->DrawLine(D2D1::Point2F(m.x1 - len * cosf(a - 0.5f), m.y1 - len * sinf(a - 0.5f)), D2D1::Point2F(m.x1, m.y1), brush.Get(), lineWidth, round.Get());
                rt->DrawLine(D2D1::Point2F(m.x1 - len * cosf(a + 0.5f), m.y1 - len * sinf(a + 0.5f)), D2D1::Point2F(m.x1, m.y1), brush.Get(), lineWidth, round.Get());
            }
            break;
        }
        case 3:     // point
            rt->FillEllipse(D2D1::Ellipse(D2D1::Point2F(m.x0, m.y0), 6, 6), brush.Get());
            break;
        }
        // The number, so "1" and "2" can be talked about.
        rt->FillEllipse(D2D1::Ellipse(D2D1::Point2F(m.badgeX, m.badgeY), badgeRadius, badgeRadius), brush.Get());
        if (numbers) {
            wchar_t n[8];
            swprintf(n, 8, L"%d", m.number);
            rt->DrawText(n, (UINT32)wcslen(n), numbers.Get(),
                         D2D1::RectF(m.badgeX - badgeRadius, m.badgeY - badgeRadius, m.badgeX + badgeRadius, m.badgeY + badgeRadius), white.Get());
        }
    }
    if (FAILED(hr = rt->EndDraw())) return hr;
    WICRect all = {0, 0, image->width, image->height};
    return bitmap->CopyPixels(&all, image->stride, (UINT)image->stride * image->height, image->pixels);
}
