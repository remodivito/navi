// Text through DirectWrite, with Navi's fonts (Figtree, Patrick Hand) loaded
// privately from files, so nothing is installed system-wide; plus the stroke
// extras the marks need (dashes, rounded rectangles, clips).
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d2d1_1.h>
#include <dwrite_3.h>
#include <wrl/client.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <cwchar>
#include <cmath>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;

// From NaviWinGfx.cpp.
ID2D1Factory1 *nw_d2d_factory(void);
ID2D1DeviceContext *nw_surface_dc(NWSurface *s);
ID2D1SolidColorBrush *nw_surface_brush(NWSurface *s);

static ComPtr<IDWriteFactory5> dwrite;
static ComPtr<IDWriteFontCollection1> navi;

static D2D1_COLOR_F colour(NWColor c) { return D2D1::ColorF(c.r, c.g, c.b, c.a); }

extern "C" int32_t nw_fonts_load(const uint16_t *const *paths, int32_t count) {
    HRESULT hr = S_OK;
    if (!dwrite && FAILED(hr = DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                                    (IUnknown **)dwrite.GetAddressOf()))) return hr;
    ComPtr<IDWriteFontSetBuilder1> builder;
    if (FAILED(hr = dwrite->CreateFontSetBuilder(&builder))) return hr;
    for (int i = 0; i < count; i++) {
        ComPtr<IDWriteFontFile> file;
        if (FAILED(hr = dwrite->CreateFontFileReference((const wchar_t *)paths[i], nullptr, &file))) return hr;
        if (FAILED(hr = builder->AddFontFile(file.Get()))) return hr;
    }
    ComPtr<IDWriteFontSet> set;
    if (FAILED(hr = builder->CreateFontSet(&set))) return hr;
    return dwrite->CreateFontCollectionFromFontSet(set.Get(), &navi);
}

// Layouts are kept and reused: the caption draws each word on its own, every
// frame, and building a DirectWrite layout each time would cost real time.
static std::unordered_map<std::wstring, ComPtr<IDWriteTextFormat>> formats;
static std::unordered_map<std::wstring, ComPtr<IDWriteTextLayout>> layouts;
static SRWLOCK cacheLock = SRWLOCK_INIT;

static ComPtr<IDWriteTextLayout> layout(const uint16_t *text, int32_t length, const uint16_t *family, float size,
                                        int32_t weight, float maxWidth) {
    if (!dwrite && FAILED(DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory5),
                                              (IUnknown **)dwrite.GetAddressOf()))) return nullptr;
    wchar_t params[96];
    swprintf(params, 96, L"|%.3f|%d|%.2f|", size, weight, maxWidth);
    std::wstring formatKey = std::wstring((const wchar_t *)family) + params;
    std::wstring key = formatKey + std::wstring((const wchar_t *)text, length);
    AcquireSRWLockExclusive(&cacheLock);
    auto hit = layouts.find(key);
    if (hit != layouts.end()) {
        ComPtr<IDWriteTextLayout> l = hit->second;
        ReleaseSRWLockExclusive(&cacheLock);
        return l;
    }
    ComPtr<IDWriteTextFormat> format;
    auto f = formats.find(formatKey);
    if (f != formats.end()) format = f->second;
    ReleaseSRWLockExclusive(&cacheLock);
    if (!format) {
        if (FAILED(dwrite->CreateTextFormat((const wchar_t *)family, navi.Get(), (DWRITE_FONT_WEIGHT)weight,
                                            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, size, L"en-gb", &format)))
            return nullptr;
        format->SetWordWrapping(maxWidth > 0 ? DWRITE_WORD_WRAPPING_WRAP : DWRITE_WORD_WRAPPING_NO_WRAP);
    }
    ComPtr<IDWriteTextLayout> l;
    if (FAILED(dwrite->CreateTextLayout((const wchar_t *)text, length, format.Get(), maxWidth > 0 ? maxWidth : 100000.0f,
                                        100000.0f, &l))) return nullptr;
    AcquireSRWLockExclusive(&cacheLock);
    if (layouts.size() > 2000) layouts.clear();
    layouts[key] = l;
    formats[formatKey] = format;
    ReleaseSRWLockExclusive(&cacheLock);
    return l;
}

extern "C" int32_t nw_text_measure(const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
                                   float maxWidth, float *width, float *height) {
    *width = *height = 0;
    ComPtr<IDWriteTextLayout> l = layout(text, length, family, size, weight, maxWidth);
    if (!l) return E_FAIL;
    DWRITE_TEXT_METRICS m;
    HRESULT hr = l->GetMetrics(&m);
    if (SUCCEEDED(hr)) {
        *width = m.widthIncludingTrailingWhitespace;
        *height = m.height;
    }
    return hr;
}

extern "C" int32_t nw_family_present(const uint16_t *family) {
    if (!navi) return 0;
    UINT32 index;
    BOOL exists = FALSE;
    navi->FindFamilyName((const wchar_t *)family, &index, &exists);
    return exists ? 1 : 0;
}

extern "C" void nw_text(NWSurface *s, const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
                        float x, float y, float maxWidth, NWColor c, NWColor halo, float haloWidth) {
    ComPtr<IDWriteTextLayout> l = layout(text, length, family, size, weight, maxWidth);
    if (!l) return;
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    if (halo.a > 0 && haloWidth > 0) {
        // A soft halo keeps writing readable on any page: the text drawn around itself.
        brush->SetColor(colour(halo));
        const int steps = 12;
        for (int i = 0; i < steps; i++) {
            float a = 6.2831853f * i / steps;
            dc->DrawTextLayout(D2D1::Point2F(x + haloWidth * cosf(a), y + haloWidth * sinf(a)), l.Get(), brush);
        }
    }
    brush->SetColor(colour(c));
    dc->DrawTextLayout(D2D1::Point2F(x, y), l.Get(), brush, D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT);
}

extern "C" void nw_polyline_dashed(NWSurface *s, const float *xy, int32_t count, float width, NWColor c,
                                   const float *dashes, int32_t dashCount, float offset) {
    if (count < 2) return;
    ID2D1Factory1 *f = nw_d2d_factory();
    ComPtr<ID2D1StrokeStyle> style;
    // Direct2D measures dashes in line widths; Navi's are in points.
    std::vector<float> d(dashes, dashes + dashCount);
    for (float &v : d) v /= width;
    if (FAILED(f->CreateStrokeStyle(D2D1::StrokeStyleProperties(D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND,
                                                                D2D1_LINE_JOIN_ROUND, 10.0f, D2D1_DASH_STYLE_CUSTOM, offset / width),
                                    d.data(), (UINT32)d.size(), &style))) return;
    ComPtr<ID2D1PathGeometry> g;
    ComPtr<ID2D1GeometrySink> sink;
    if (FAILED(f->CreatePathGeometry(&g)) || FAILED(g->Open(&sink))) return;
    sink->BeginFigure(D2D1::Point2F(xy[0], xy[1]), D2D1_FIGURE_BEGIN_HOLLOW);
    for (int i = 1; i < count; i++) sink->AddLine(D2D1::Point2F(xy[2 * i], xy[2 * i + 1]));
    sink->EndFigure(D2D1_FIGURE_END_OPEN);
    sink->Close();
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    brush->SetColor(colour(c));
    nw_surface_dc(s)->DrawGeometry(g.Get(), brush, width, style.Get());
}

extern "C" void nw_round_rect(NWSurface *s, float x, float y, float w, float h, float radius, NWColor fill, NWColor stroke,
                              float strokeWidth) {
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    D2D1_ROUNDED_RECT r = D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), radius, radius);
    if (fill.a > 0) {
        brush->SetColor(colour(fill));
        dc->FillRoundedRectangle(r, brush);
    }
    if (stroke.a > 0 && strokeWidth > 0) {
        brush->SetColor(colour(stroke));
        dc->DrawRoundedRectangle(r, brush, strokeWidth);
    }
}

// MARK: Text drawn once and kept

ID2D1Device *nw_d2d_device(void);

struct CachedText {
    ComPtr<ID2D1Bitmap1> bitmap;
    float pad;   // the halo's margin around the text
};
static std::unordered_map<std::wstring, CachedText> textBitmaps;
static ComPtr<ID2D1DeviceContext> bakeDC;

extern "C" void nw_text_cached(NWSurface *s, const uint16_t *text, int32_t length, const uint16_t *family, float size, int32_t weight,
                               float x, float y, NWColor c, NWColor halo, float haloWidth, float opacity, float clipWidth) {
    if (opacity <= 0 || length <= 0) return;
    wchar_t params[160];
    swprintf(params, 160, L"|%.3f|%d|%.3f,%.3f,%.3f,%.3f|%.3f,%.3f,%.3f,%.3f|%.3f|", size, weight, c.r, c.g, c.b, c.a,
             halo.r, halo.g, halo.b, halo.a, haloWidth);
    std::wstring key = std::wstring((const wchar_t *)family) + params + std::wstring((const wchar_t *)text, length);
    auto hit = textBitmaps.find(key);
    if (hit == textBitmaps.end()) {
        ComPtr<IDWriteTextLayout> l = layout(text, length, family, size, weight, 0);
        if (!l) return;
        DWRITE_TEXT_METRICS m;
        if (FAILED(l->GetMetrics(&m))) return;
        if (!bakeDC && FAILED(nw_d2d_device()->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &bakeDC))) return;
        float pad = haloWidth + 2;
        UINT32 w = (UINT32)ceilf(m.widthIncludingTrailingWhitespace + pad * 2), h = (UINT32)ceilf(m.height + pad * 2);
        CachedText entry;
        entry.pad = pad;
        D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,
                                                                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
        if (FAILED(bakeDC->CreateBitmap(D2D1::SizeU(w, h), nullptr, 0, &props, &entry.bitmap))) return;
        ComPtr<ID2D1SolidColorBrush> brush;
        bakeDC->SetTarget(entry.bitmap.Get());
        bakeDC->BeginDraw();
        bakeDC->Clear(D2D1::ColorF(0, 0, 0, 0));
        bakeDC->CreateSolidColorBrush(D2D1::ColorF(halo.r, halo.g, halo.b, halo.a), &brush);
        if (halo.a > 0 && haloWidth > 0) {
            for (int i = 0; i < 12; i++) {
                float a = 6.2831853f * i / 12;
                bakeDC->DrawTextLayout(D2D1::Point2F(pad + haloWidth * cosf(a), pad + haloWidth * sinf(a)), l.Get(), brush.Get());
            }
        }
        brush->SetColor(D2D1::ColorF(c.r, c.g, c.b, c.a));
        bakeDC->DrawTextLayout(D2D1::Point2F(pad, pad), l.Get(), brush.Get());
        bakeDC->EndDraw();
        bakeDC->SetTarget(nullptr);
        if (textBitmaps.size() > 300) textBitmaps.clear();
        hit = textBitmaps.emplace(key, entry).first;
    }
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    D2D1_SIZE_F size2 = hit->second.bitmap->GetSize();
    float pad = hit->second.pad;
    if (clipWidth > 0) dc->PushAxisAlignedClip(D2D1::RectF(x - pad, y - pad, x + clipWidth, y + size2.height), D2D1_ANTIALIAS_MODE_ALIASED);
    dc->DrawBitmap(hit->second.bitmap.Get(), D2D1::RectF(x - pad, y - pad, x - pad + size2.width, y - pad + size2.height), opacity);
    if (clipWidth > 0) dc->PopAxisAlignedClip();
}

// MARK: Patterns and gradients

// The checkerboard as one tile (two cells by two, the cells filled), kept, and
// repeated by a bitmap brush: a big highlight is one fill, not thousands.
static std::unordered_map<std::wstring, ComPtr<ID2D1BitmapBrush1>> checkerBrushes;

extern "C" void nw_checker(NWSurface *s, float x, float y, float w, float h, float radius, float cell, NWColor base, NWColor cells) {
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    D2D1_ROUNDED_RECT r = D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), radius, radius);
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    brush->SetColor(D2D1::ColorF(base.r, base.g, base.b, base.a));
    dc->FillRoundedRectangle(r, brush);
    if (cells.a <= 0) return;
    UINT32 c = (UINT32)fmaxf(1, roundf(cell));
    wchar_t keyText[96];
    swprintf(keyText, 96, L"%u|%.3f,%.3f,%.3f,%.3f", c, cells.r, cells.g, cells.b, cells.a);
    std::wstring key(keyText);
    auto hit = checkerBrushes.find(key);
    if (hit == checkerBrushes.end()) {
        if (!bakeDC && FAILED(nw_d2d_device()->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, &bakeDC))) return;
        ComPtr<ID2D1Bitmap1> tile;
        D2D1_BITMAP_PROPERTIES1 props = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET,
                                                                D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
        if (FAILED(bakeDC->CreateBitmap(D2D1::SizeU(c * 2, c * 2), nullptr, 0, &props, &tile))) return;
        ComPtr<ID2D1SolidColorBrush> paint;
        bakeDC->SetTarget(tile.Get());
        bakeDC->BeginDraw();
        bakeDC->Clear(D2D1::ColorF(0, 0, 0, 0));
        bakeDC->CreateSolidColorBrush(D2D1::ColorF(cells.r, cells.g, cells.b, cells.a), &paint);
        bakeDC->FillRectangle(D2D1::RectF(0, 0, (float)c, (float)c), paint.Get());
        bakeDC->FillRectangle(D2D1::RectF((float)c, (float)c, (float)c * 2, (float)c * 2), paint.Get());
        bakeDC->EndDraw();
        bakeDC->SetTarget(nullptr);
        ComPtr<ID2D1BitmapBrush1> pattern;
        if (FAILED(dc->CreateBitmapBrush(tile.Get(), D2D1::BitmapBrushProperties1(D2D1_EXTEND_MODE_WRAP, D2D1_EXTEND_MODE_WRAP,
                                                                                  D2D1_INTERPOLATION_MODE_NEAREST_NEIGHBOR), &pattern))) return;
        if (checkerBrushes.size() > 64) checkerBrushes.clear();
        hit = checkerBrushes.emplace(key, pattern).first;
    }
    // The pattern starts at the rect's corner, as the Mac's rows do.
    hit->second->SetTransform(D2D1::Matrix3x2F::Translation(roundf(x), roundf(y)));
    dc->FillRoundedRectangle(r, hit->second.Get());
}

extern "C" void nw_round_rect_gradient(NWSurface *s, float x, float y, float w, float h, float radius, NWColor top, NWColor bottom,
                                       NWColor stroke, float strokeWidth) {
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    D2D1_ROUNDED_RECT r = D2D1::RoundedRect(D2D1::RectF(x, y, x + w, y + h), radius, radius);
    D2D1_GRADIENT_STOP stops[] = {{0, D2D1::ColorF(top.r, top.g, top.b, top.a)}, {1, D2D1::ColorF(bottom.r, bottom.g, bottom.b, bottom.a)}};
    ComPtr<ID2D1GradientStopCollection> collection;
    ComPtr<ID2D1LinearGradientBrush> fill;
    if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 2, &collection)) &&
        SUCCEEDED(dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(D2D1::Point2F(x, y), D2D1::Point2F(x, y + h)),
                                                collection.Get(), &fill)))
        dc->FillRoundedRectangle(r, fill.Get());
    if (stroke.a > 0 && strokeWidth > 0) {
        ID2D1SolidColorBrush *brush = nw_surface_brush(s);
        brush->SetColor(D2D1::ColorF(stroke.r, stroke.g, stroke.b, stroke.a));
        dc->DrawRoundedRectangle(r, brush, strokeWidth);
    }
}

extern "C" void nw_pane(NWSurface *s, const NWPane *p) {
    ID2D1DeviceContext *dc = nw_surface_dc(s);
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    float o = p->opacity;
    if (o <= 0) return;
    D2D1_ROUNDED_RECT pane = D2D1::RoundedRect(D2D1::RectF(p->x, p->y, p->x + p->w, p->y + p->h), p->radius, p->radius);
    // The shadow: a soft falloff, as rings of rounded rects growing and fading.
    if (p->shadowOpacity > 0) {
        const int rings = 8;
        for (int i = rings; i >= 1; i--) {
            float grow = p->shadowBlur * i / rings;
            float a = p->shadowOpacity * o * 0.35f * (1.0f - (float)(i - 1) / rings) / rings * 2.0f;
            brush->SetColor(D2D1::ColorF(0, 0, 0, a));
            dc->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(p->x - grow, p->y - grow + p->shadowOffset,
                                                                   p->x + p->w + grow, p->y + p->h + grow + p->shadowOffset),
                                                       p->radius + grow, p->radius + grow), brush);
        }
    }
    brush->SetColor(D2D1::ColorF(p->fill.r, p->fill.g, p->fill.b, p->fill.a * o));
    dc->FillRoundedRectangle(pane, brush);
    // The sheen: white fading out over the top `sheenDepth`.
    if (p->sheenAlpha > 0 && p->h > 0) {
        D2D1_GRADIENT_STOP stops[] = {{0, D2D1::ColorF(1, 1, 1, p->sheenAlpha * o)},
                                      {fminf(1, p->sheenDepth / p->h), D2D1::ColorF(1, 1, 1, 0)},
                                      {1, D2D1::ColorF(1, 1, 1, 0)}};
        ComPtr<ID2D1GradientStopCollection> collection;
        ComPtr<ID2D1LinearGradientBrush> sheen;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 3, &collection)) &&
            SUCCEEDED(dc->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties(D2D1::Point2F(p->x, p->y), D2D1::Point2F(p->x, p->y + p->h)),
                                                    collection.Get(), &sheen)))
            dc->FillRoundedRectangle(pane, sheen.Get());
    }
    // The catch light: Navi's light glowing on the pane, clipped to it by the fill.
    if (p->catchRadius > 0 && p->catchColour.a > 0) {
        NWColor c = p->catchColour;
        D2D1_GRADIENT_STOP stops[] = {{0, D2D1::ColorF(c.r, c.g, c.b, c.a * o)},
                                      {0.45f, D2D1::ColorF(c.r, c.g, c.b, c.a * 0.25f * o)},
                                      {1, D2D1::ColorF(c.r, c.g, c.b, 0)}};
        ComPtr<ID2D1GradientStopCollection> collection;
        ComPtr<ID2D1RadialGradientBrush> glow;
        if (SUCCEEDED(dc->CreateGradientStopCollection(stops, 3, &collection)) &&
            SUCCEEDED(dc->CreateRadialGradientBrush(D2D1::RadialGradientBrushProperties(D2D1::Point2F(p->catchX, p->catchY), D2D1::Point2F(0, 0),
                                                                                        p->catchRadius, p->catchRadius),
                                                    collection.Get(), &glow)))
            dc->FillRoundedRectangle(pane, glow.Get());
    }
    if (p->hairline.a > 0) {
        brush->SetColor(D2D1::ColorF(p->hairline.r, p->hairline.g, p->hairline.b, p->hairline.a * o));
        D2D1_ROUNDED_RECT inner = D2D1::RoundedRect(D2D1::RectF(p->x + 0.5f, p->y + 0.5f, p->x + p->w - 0.5f, p->y + p->h - 0.5f),
                                                    p->radius - 0.5f, p->radius - 0.5f);
        dc->DrawRoundedRectangle(inner, brush, 1.0f);
    }
}

extern "C" void nw_dim_except(NWSurface *s, float w, float h, float cx, float cy, float radius, NWColor c) {
    ID2D1Factory1 *f = nw_d2d_factory();
    ComPtr<ID2D1RectangleGeometry> all;
    ComPtr<ID2D1EllipseGeometry> hole;
    ComPtr<ID2D1GeometryGroup> group;
    if (FAILED(f->CreateRectangleGeometry(D2D1::RectF(0, 0, w, h), &all)) ||
        FAILED(f->CreateEllipseGeometry(D2D1::Ellipse(D2D1::Point2F(cx, cy), radius, radius), &hole))) return;
    ID2D1Geometry *parts[] = {all.Get(), hole.Get()};
    if (FAILED(f->CreateGeometryGroup(D2D1_FILL_MODE_ALTERNATE, parts, 2, &group))) return;
    ID2D1SolidColorBrush *brush = nw_surface_brush(s);
    brush->SetColor(colour(c));
    nw_surface_dc(s)->FillGeometry(group.Get(), brush);
}

extern "C" void nw_clip_push(NWSurface *s, float x, float y, float w, float h) {
    nw_surface_dc(s)->PushAxisAlignedClip(D2D1::RectF(x, y, x + w, y + h), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
}

extern "C" void nw_clip_pop(NWSurface *s) { nw_surface_dc(s)->PopAxisAlignedClip(); }
