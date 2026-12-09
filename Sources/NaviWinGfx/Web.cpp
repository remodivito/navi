// A web page in a window of its own, for the note card and the sketch engine (WebView2, the
// Windows twin of the Mac's WKWebView). Two kinds: a plain window the page fills (the note: it
// takes clicks and drags), or a see-through layer over a display that clicks pass through (the
// marks a sketch draws on the screen), which hosts the page in DirectComposition so only what the
// page draws shows. The page talks back with `chrome.webview.postMessage(…)`, which arrives as
// JSON through the callback; scripts go the other way. Main thread (STA), from Navi's run loop.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <dcomp.h>
#include <shlobj.h>
#include <wrl.h>
#include <wrl/event.h>
#include <string>
#include <vector>
#include "WebView2.h"
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;
using Microsoft::WRL::Callback;

struct NWWeb {
    HWND hwnd = nullptr;
    bool layer = false;           // the see-through, click-through kind
    NWWebCallback callback = nullptr;
    void *context = nullptr;
    ComPtr<ICoreWebView2Controller> controller;
    ComPtr<ICoreWebView2CompositionController> composition;
    ComPtr<ICoreWebView2> view;
    ComPtr<IDCompositionDevice> dcomp;
    ComPtr<IDCompositionTarget> target;
    ComPtr<IDCompositionVisual> visual;
    bool ready = false;           // the page has loaded
    std::wstring html;            // a page waiting for the view
    std::vector<std::wstring> scripts;   // scripts waiting for the page
    bool closed = false;
};

static void tell(NWWeb *w, int32_t event, const wchar_t *text) {
    if (w->callback && !w->closed) w->callback(w->context, event, (const uint16_t *)text);
}

static void fit(NWWeb *w) {
    if (!w->controller) return;
    RECT r;
    GetClientRect(w->hwnd, &r);
    w->controller->put_Bounds(r);
}

static LRESULT CALLBACK webProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    NWWeb *w = (NWWeb *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
    switch (msg) {
    case WM_SIZE:
        if (w) fit(w);
        return 0;
    case WM_NCHITTEST:
        if (w && w->layer) return HTTRANSPARENT;
        break;
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;   // the app being learned keeps the focus
    }
    return DefWindowProcW(hwnd, msg, wp, lp);
}

/// Navi's own data folder for the browser engine: %LOCALAPPDATA%\Navi\WebView2 (an installed
/// app's folder isn't writable, and the default sits next to the exe).
static std::wstring dataFolder() {
    PWSTR local = nullptr;
    std::wstring out;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local)) && local) out = std::wstring(local) + L"\\Navi\\WebView2";
    CoTaskMemFree(local);
    return out;
}

static void started(NWWeb *w) {
    w->view->add_WebMessageReceived(Callback<ICoreWebView2WebMessageReceivedEventHandler>(
        [w](ICoreWebView2 *, ICoreWebView2WebMessageReceivedEventArgs *args) -> HRESULT {
            LPWSTR json = nullptr;
            if (SUCCEEDED(args->get_WebMessageAsJson(&json)) && json) { tell(w, 1, json); CoTaskMemFree(json); }
            return S_OK;
        }).Get(), nullptr);
    w->view->add_NavigationCompleted(Callback<ICoreWebView2NavigationCompletedEventHandler>(
        [w](ICoreWebView2 *, ICoreWebView2NavigationCompletedEventArgs *args) -> HRESULT {
            BOOL ok = FALSE;
            args->get_IsSuccess(&ok);
            w->ready = true;
            for (auto &s : w->scripts) w->view->ExecuteScript(s.c_str(), nullptr);
            w->scripts.clear();
            tell(w, ok ? 0 : 2, ok ? L"ready" : L"the page didn't load");
            return S_OK;
        }).Get(), nullptr);
    ComPtr<ICoreWebView2Settings> settings;
    if (SUCCEEDED(w->view->get_Settings(&settings)) && settings) {
        settings->put_AreDefaultContextMenusEnabled(FALSE);
        settings->put_AreDevToolsEnabled(FALSE);
        settings->put_IsStatusBarEnabled(FALSE);
        settings->put_IsZoomControlEnabled(FALSE);
        settings->put_AreHostObjectsAllowed(FALSE);
    }
    ComPtr<ICoreWebView2Controller2> c2;
    if (SUCCEEDED(w->controller.As(&c2))) {
        COREWEBVIEW2_COLOR clear = {0, 0, 0, 0};
        c2->put_DefaultBackgroundColor(clear);
    }
    fit(w);
    w->controller->put_IsVisible(TRUE);
    if (!w->html.empty()) { w->view->NavigateToString(w->html.c_str()); w->html.clear(); }
}

extern "C" void *nw_web_open(int32_t layer, NWWebCallback callback, void *context) {
    // WebView2 wants a single-threaded apartment on this thread (the main one); OLE drag and drop
    // asks for the same, so whichever comes first sets it up.
    OleInitialize(nullptr);
    static bool registered = false;
    if (!registered) {
        WNDCLASSEXW wc = {sizeof(wc)};
        wc.lpfnWndProc = webProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.hCursor = LoadCursorW(nullptr, MAKEINTRESOURCEW(32512));
        wc.lpszClassName = L"NaviWeb";
        RegisterClassExW(&wc);
        registered = true;
    }
    NWWeb *w = new NWWeb();
    w->layer = layer != 0;
    w->callback = callback;
    w->context = context;
    DWORD ex = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
    if (w->layer) ex |= WS_EX_NOREDIRECTIONBITMAP | WS_EX_TRANSPARENT;
    w->hwnd = CreateWindowExW(ex, L"NaviWeb", L"Navi", WS_POPUP, 0, 0, 400, 200, nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!w->hwnd) { delete w; return nullptr; }
    SetWindowLongPtrW(w->hwnd, GWLP_USERDATA, (LONG_PTR)w);
    if (!w->layer) {
        // Windows 11 rounds the note's corners, as the Mac's paper is.
        DWORD round = 2;   // DWMWCP_ROUND
        typedef HRESULT(WINAPI * SetAttr)(HWND, DWORD, LPCVOID, DWORD);
        if (HMODULE dwm = LoadLibraryW(L"dwmapi.dll")) {
            if (auto set = (SetAttr)GetProcAddress(dwm, "DwmSetWindowAttribute")) set(w->hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &round, sizeof(round));
        }
    }
    std::wstring folder = dataFolder();
    HRESULT hr = CreateCoreWebView2EnvironmentWithOptions(nullptr, folder.empty() ? nullptr : folder.c_str(), nullptr,
        Callback<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler>([w](HRESULT result, ICoreWebView2Environment *env) -> HRESULT {
            if (w->closed) return S_OK;
            if (FAILED(result) || !env) { tell(w, 2, L"WebView2 isn't available"); return S_OK; }
            if (w->layer) {
                ComPtr<ICoreWebView2Environment3> env3;
                if (FAILED(env->QueryInterface(IID_PPV_ARGS(&env3)))) { tell(w, 2, L"WebView2 is too old for a see-through layer"); return S_OK; }
                return env3->CreateCoreWebView2CompositionController(w->hwnd,
                    Callback<ICoreWebView2CreateCoreWebView2CompositionControllerCompletedHandler>(
                        [w](HRESULT r, ICoreWebView2CompositionController *comp) -> HRESULT {
                            if (w->closed) return S_OK;
                            if (FAILED(r) || !comp) { tell(w, 2, L"WebView2 couldn't make a see-through layer"); return S_OK; }
                            w->composition = comp;
                            comp->QueryInterface(IID_PPV_ARGS(&w->controller));
                            w->controller->get_CoreWebView2(&w->view);
                            if (FAILED(DCompositionCreateDevice(nullptr, IID_PPV_ARGS(&w->dcomp))) ||
                                FAILED(w->dcomp->CreateTargetForHwnd(w->hwnd, TRUE, &w->target)) ||
                                FAILED(w->dcomp->CreateVisual(&w->visual))) { tell(w, 2, L"DirectComposition failed"); return S_OK; }
                            w->target->SetRoot(w->visual.Get());
                            comp->put_RootVisualTarget(w->visual.Get());
                            w->dcomp->Commit();
                            started(w);
                            return S_OK;
                        }).Get());
            }
            return env->CreateCoreWebView2Controller(w->hwnd,
                Callback<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler>(
                    [w](HRESULT r, ICoreWebView2Controller *controller) -> HRESULT {
                        if (w->closed) return S_OK;
                        if (FAILED(r) || !controller) { tell(w, 2, L"WebView2 couldn't open"); return S_OK; }
                        w->controller = controller;
                        controller->get_CoreWebView2(&w->view);
                        started(w);
                        return S_OK;
                    }).Get());
        }).Get());
    if (FAILED(hr)) tell(w, 2, L"WebView2 isn't installed");
    return w;
}

extern "C" void nw_web_load(void *handle, const uint16_t *html) {
    NWWeb *w = (NWWeb *)handle;
    if (!w || !html) return;
    w->ready = false;
    if (w->view) w->view->NavigateToString((const wchar_t *)html);
    else w->html = (const wchar_t *)html;
}

extern "C" void nw_web_run(void *handle, const uint16_t *script) {
    NWWeb *w = (NWWeb *)handle;
    if (!w || !script) return;
    if (w->ready && w->view) w->view->ExecuteScript((const wchar_t *)script, nullptr);
    else w->scripts.push_back((const wchar_t *)script);
}

extern "C" void nw_web_place(void *handle, int32_t x, int32_t y, int32_t width, int32_t height, int32_t show) {
    NWWeb *w = (NWWeb *)handle;
    if (!w) return;
    UINT flags = SWP_NOACTIVATE | (show ? SWP_SHOWWINDOW : 0);
    SetWindowPos(w->hwnd, HWND_TOPMOST, x, y, width, height, flags);
    fit(w);
}

extern "C" void nw_web_hide(void *handle) {
    NWWeb *w = (NWWeb *)handle;
    if (w) ShowWindow(w->hwnd, SW_HIDE);
}

extern "C" int32_t nw_web_visible(void *handle) {
    NWWeb *w = (NWWeb *)handle;
    return w && IsWindowVisible(w->hwnd) ? 1 : 0;
}

extern "C" void nw_web_frame(void *handle, int32_t *out) {
    NWWeb *w = (NWWeb *)handle;
    RECT r = {};
    if (w) GetWindowRect(w->hwnd, &r);
    out[0] = r.left; out[1] = r.top; out[2] = r.right; out[3] = r.bottom;
}

extern "C" void nw_web_exclude_from_capture(void *handle, int32_t exclude) {
    NWWeb *w = (NWWeb *)handle;
    if (w) SetWindowDisplayAffinity(w->hwnd, exclude ? 0x11 /* WDA_EXCLUDEFROMCAPTURE */ : WDA_NONE);
}

extern "C" void *nw_web_hwnd(void *handle) { return handle ? (void *)((NWWeb *)handle)->hwnd : nullptr; }

extern "C" void nw_web_close(void *handle) {
    NWWeb *w = (NWWeb *)handle;
    if (!w) return;
    w->closed = true;
    if (w->controller) w->controller->Close();
    DestroyWindow(w->hwnd);
    // The handlers above hold `w`: it stays allocated (a few per run at most).
}
