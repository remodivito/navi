// Files dragged over a window (OLE drag and drop): unlike WM_DROPFILES, it says when a
// drag comes over and leaves, so the type bar can say what dropping will do.

#include <windows.h>
#include <ole2.h>
#include <shellapi.h>
#include <string>
#include "NaviWinGfx.h"

namespace {

class Target : public IDropTarget {
public:
    Target(NWDropCallback callback, void *context) : callback(callback), context(context) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **out) override {
        if (riid == IID_IUnknown || riid == IID_IDropTarget) { *out = this; AddRef(); return S_OK; }
        *out = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&refs); }
    ULONG STDMETHODCALLTYPE Release() override {
        ULONG n = InterlockedDecrement(&refs);
        if (n == 0) delete this;
        return n;
    }

    HRESULT STDMETHODCALLTYPE DragEnter(IDataObject *data, DWORD, POINTL, DWORD *effect) override {
        FORMATETC format = { CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL };
        files = data && data->QueryGetData(&format) == S_OK;
        *effect = files ? DROPEFFECT_COPY : DROPEFFECT_NONE;
        if (files) callback(context, 0, nullptr);
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragOver(DWORD, POINTL, DWORD *effect) override {
        *effect = files ? DROPEFFECT_COPY : DROPEFFECT_NONE;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE DragLeave() override {
        if (files) callback(context, 1, nullptr);
        files = false;
        return S_OK;
    }
    HRESULT STDMETHODCALLTYPE Drop(IDataObject *data, DWORD, POINTL, DWORD *effect) override {
        *effect = DROPEFFECT_NONE;
        if (!files) return S_OK;
        files = false;
        FORMATETC format = { CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL };
        STGMEDIUM medium = {};
        std::wstring paths;
        if (SUCCEEDED(data->GetData(&format, &medium))) {
            HDROP drop = (HDROP)GlobalLock(medium.hGlobal);
            if (drop) {
                UINT count = DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
                for (UINT i = 0; i < count; i++) {
                    UINT n = DragQueryFileW(drop, i, nullptr, 0);
                    std::wstring one(n + 1, L'\0');
                    if (DragQueryFileW(drop, i, &one[0], n + 1) > 0) {
                        one.resize(n);
                        paths += one;
                        paths += L'\n';
                    }
                }
                GlobalUnlock(medium.hGlobal);
            }
            ReleaseStgMedium(&medium);
            *effect = DROPEFFECT_COPY;
        }
        callback(context, 2, (const uint16_t *)paths.c_str());
        return S_OK;
    }

private:
    LONG refs = 1;
    bool files = false;
    NWDropCallback callback;
    void *context;
};

}

extern "C" int32_t nw_drop_register(void *window, NWDropCallback callback, void *context) {
    HRESULT hr = OleInitialize(nullptr);
    if (FAILED(hr)) return hr;
    Target *target = new Target(callback, context);
    hr = RegisterDragDrop((HWND)window, target);
    target->Release();   // the window holds it now
    return hr;
}

extern "C" void nw_drop_revoke(void *window) { RevokeDragDrop((HWND)window); }
