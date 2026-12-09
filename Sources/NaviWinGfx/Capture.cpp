// Screen capture through Windows Graphics Capture, and JPEG encoding through
// WIC. WGC leaves out windows marked WDA_EXCLUDEFROMCAPTURE, so Navi's own
// overlay never appears in what Claude sees.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d11.h>
#include <dxgi1_2.h>
#include <roapi.h>
#include <winstring.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <windows.graphics.capture.h>
#include <windows.graphics.directx.direct3d11.interop.h>
#include <Windows.Graphics.Capture.Interop.h>
#include <stdlib.h>
#include <string.h>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;
namespace WGC = ABI::Windows::Graphics::Capture;
namespace WGD = ABI::Windows::Graphics::DirectX;
namespace WD3D = ABI::Windows::Graphics::DirectX::Direct3D11;

// Capture has its own device, used under a lock, so it can run off the main
// thread without touching the overlay's (whose immediate context isn't thread safe).
static SRWLOCK lock = SRWLOCK_INIT;
static ID3D11Device *captureDevice;

static ID3D11Device *nw_d3d_device(void) {
    if (!captureDevice)
        D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                          nullptr, 0, D3D11_SDK_VERSION, &captureDevice, nullptr, nullptr);
    return captureDevice;
}

struct Locked {
    Locked() { AcquireSRWLockExclusive(&lock); }
    ~Locked() { ReleaseSRWLockExclusive(&lock); }
};

static HRESULT factory(const wchar_t *cls, REFIID iid, void **out) {
    HSTRING_HEADER header;
    HSTRING name;
    HRESULT hr = WindowsCreateStringReference(cls, (UINT32)wcslen(cls), &header, &name);
    if (FAILED(hr)) return hr;
    return RoGetActivationFactory(name, iid, out);
}

static ComPtr<WD3D::IDirect3DDevice> winrtDevice() {
    static ComPtr<WD3D::IDirect3DDevice> device;
    if (device) return device;
    ComPtr<IDXGIDevice> dxgi;
    ComPtr<IInspectable> inspectable;
    if (!nw_d3d_device() || FAILED(nw_d3d_device()->QueryInterface(IID_PPV_ARGS(&dxgi))) ||
        FAILED(CreateDirect3D11DeviceFromDXGIDevice(dxgi.Get(), &inspectable))) return nullptr;
    inspectable.As(&device);
    return device;
}

extern "C" int32_t nw_capture_supported(void) {
    ComPtr<WGC::IGraphicsCaptureSessionStatics> statics;
    boolean ok = false;
    if (FAILED(factory(L"Windows.Graphics.Capture.GraphicsCaptureSession", IID_PPV_ARGS(&statics)))) return 0;
    statics->IsSupported(&ok);
    return ok ? 1 : 0;
}

extern "C" int32_t nw_capture_monitor(void *monitor, int32_t cursor, NWImage *out) {
    memset(out, 0, sizeof(*out));
    Locked locked;
    // WinRT on whichever thread this runs on; already set up is fine.
    HRESULT init = RoInitialize(RO_INIT_MULTITHREADED);
    (void)init;
    ComPtr<IGraphicsCaptureItemInterop> interop;
    ComPtr<WGC::IGraphicsCaptureItem> item;
    HRESULT hr = factory(L"Windows.Graphics.Capture.GraphicsCaptureItem", IID_PPV_ARGS(&interop));
    if (FAILED(hr)) return hr;
    if (FAILED(hr = interop->CreateForMonitor((HMONITOR)monitor, IID_PPV_ARGS(&item)))) return hr;
    ABI::Windows::Graphics::SizeInt32 size;
    if (FAILED(hr = item->get_Size(&size))) return hr;

    ComPtr<WD3D::IDirect3DDevice> device = winrtDevice();
    if (!device) return E_FAIL;
    ComPtr<WGC::IDirect3D11CaptureFramePoolStatics2> poolStatics;
    ComPtr<WGC::IDirect3D11CaptureFramePool> pool;
    ComPtr<WGC::IGraphicsCaptureSession> session;
    if (FAILED(hr = factory(L"Windows.Graphics.Capture.Direct3D11CaptureFramePool", IID_PPV_ARGS(&poolStatics)))) return hr;
    if (FAILED(hr = poolStatics->CreateFreeThreaded(device.Get(), WGD::DirectXPixelFormat_B8G8R8A8UIntNormalized, 1, size, &pool))) return hr;
    if (FAILED(hr = pool->CreateCaptureSession(item.Get(), &session))) return hr;
    ComPtr<WGC::IGraphicsCaptureSession2> session2;
    if (SUCCEEDED(session.As(&session2))) session2->put_IsCursorCaptureEnabled(cursor ? true : false);
    // No yellow border round the screen. Windows may refuse; then it shows briefly.
    ComPtr<WGC::IGraphicsCaptureSession3> session3;
    if (SUCCEEDED(session.As(&session3))) session3->put_IsBorderRequired(false);

    ComPtr<WGC::IDirect3D11CaptureFrame> frame;
    if (SUCCEEDED(hr = session->StartCapture())) {
        for (int i = 0; i < 1000 && !frame; i++) {
            if (FAILED(hr = pool->TryGetNextFrame(&frame))) break;
            if (!frame) Sleep(1);
        }
    }
    ComPtr<ABI::Windows::Foundation::IClosable> closer;
    if (!frame) {
        if (SUCCEEDED(session.As(&closer))) closer->Close();
        if (SUCCEEDED(pool.As(&closer))) closer->Close();
        return FAILED(hr) ? hr : HRESULT_FROM_WIN32(ERROR_TIMEOUT);
    }

    ComPtr<WD3D::IDirect3DSurface> surface;
    ComPtr<::Windows::Graphics::DirectX::Direct3D11::IDirect3DDxgiInterfaceAccess> access;
    ComPtr<ID3D11Texture2D> texture;
    hr = frame->get_Surface(&surface);
    if (SUCCEEDED(hr)) hr = surface.As(&access);
    if (SUCCEEDED(hr)) hr = access->GetInterface(IID_PPV_ARGS(&texture));
    if (SUCCEEDED(hr)) {
        D3D11_TEXTURE2D_DESC desc;
        texture->GetDesc(&desc);
        desc.Usage = D3D11_USAGE_STAGING;
        desc.BindFlags = 0;
        desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        desc.MiscFlags = 0;
        ComPtr<ID3D11Texture2D> staging;
        ComPtr<ID3D11DeviceContext> context;
        nw_d3d_device()->GetImmediateContext(&context);
        hr = nw_d3d_device()->CreateTexture2D(&desc, nullptr, &staging);
        if (SUCCEEDED(hr)) {
            context->CopyResource(staging.Get(), texture.Get());
            D3D11_MAPPED_SUBRESOURCE map;
            hr = context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &map);
            if (SUCCEEDED(hr)) {
                out->width = (int32_t)desc.Width;
                out->height = (int32_t)desc.Height;
                out->stride = out->width * 4;
                out->pixels = (uint8_t *)malloc((size_t)out->stride * out->height);
                for (int y = 0; y < out->height && out->pixels; y++)
                    memcpy(out->pixels + (size_t)y * out->stride, (uint8_t *)map.pData + (size_t)y * map.RowPitch, out->stride);
                context->Unmap(staging.Get(), 0);
                if (!out->pixels) hr = E_OUTOFMEMORY;
            }
        }
    }
    frame.As(&closer);
    if (closer) closer->Close();
    if (SUCCEEDED(session.As(&closer))) closer->Close();
    if (SUCCEEDED(pool.As(&closer))) closer->Close();
    return hr;
}

extern "C" void nw_image_free(NWImage *image) {
    free(image->pixels);
    memset(image, 0, sizeof(*image));
}

extern "C" void nw_free(void *p) { CoTaskMemFree(p); }

extern "C" int32_t nw_jpeg(const NWImage *image, int32_t width, int32_t height, float quality, uint8_t **data, int32_t *length) {
    *data = nullptr;
    *length = 0;
    HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    (void)init;
    ComPtr<IWICImagingFactory> wic;
    HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));
    if (FAILED(hr)) return hr;
    ComPtr<IWICBitmap> bitmap;
    ComPtr<IWICBitmapScaler> scaler;
    ComPtr<IWICFormatConverter> bgr;
    ComPtr<IStream> stream;
    ComPtr<IWICBitmapEncoder> encoder;
    ComPtr<IWICBitmapFrameEncode> frame;
    ComPtr<IPropertyBag2> props;
    if (FAILED(hr = wic->CreateBitmapFromMemory(image->width, image->height, GUID_WICPixelFormat32bppBGRA, image->stride,
                                                (UINT)image->stride * image->height, image->pixels, &bitmap))) return hr;
    if (FAILED(hr = wic->CreateBitmapScaler(&scaler))) return hr;
    if (FAILED(hr = scaler->Initialize(bitmap.Get(), width, height, WICBitmapInterpolationModeHighQualityCubic))) return hr;
    if (FAILED(hr = wic->CreateFormatConverter(&bgr))) return hr;
    if (FAILED(hr = bgr->Initialize(scaler.Get(), GUID_WICPixelFormat24bppBGR, WICBitmapDitherTypeNone, nullptr, 0, WICBitmapPaletteTypeCustom))) return hr;
    if (FAILED(hr = CreateStreamOnHGlobal(nullptr, TRUE, &stream))) return hr;
    if (FAILED(hr = wic->CreateEncoder(GUID_ContainerFormatJpeg, nullptr, &encoder))) return hr;
    if (FAILED(hr = encoder->Initialize(stream.Get(), WICBitmapEncoderNoCache))) return hr;
    if (FAILED(hr = encoder->CreateNewFrame(&frame, &props))) return hr;
    PROPBAG2 option = {};
    option.pstrName = (LPOLESTR)L"ImageQuality";
    VARIANT value;
    VariantInit(&value);
    value.vt = VT_R4;
    value.fltVal = quality;
    props->Write(1, &option, &value);
    WICPixelFormatGUID format = GUID_WICPixelFormat24bppBGR;
    if (FAILED(hr = frame->Initialize(props.Get()))) return hr;
    if (FAILED(hr = frame->SetSize(width, height))) return hr;
    if (FAILED(hr = frame->SetPixelFormat(&format))) return hr;
    if (FAILED(hr = frame->WriteSource(bgr.Get(), nullptr))) return hr;
    if (FAILED(hr = frame->Commit())) return hr;
    if (FAILED(hr = encoder->Commit())) return hr;
    HGLOBAL global;
    if (FAILED(hr = GetHGlobalFromStream(stream.Get(), &global))) return hr;
    SIZE_T size = GlobalSize(global);
    void *bytes = GlobalLock(global);
    *data = (uint8_t *)CoTaskMemAlloc(size);
    if (*data) {
        memcpy(*data, bytes, size);
        *length = (int32_t)size;
    }
    GlobalUnlock(global);
    return *data ? S_OK : E_OUTOFMEMORY;
}
