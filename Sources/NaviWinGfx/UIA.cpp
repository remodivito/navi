// Reading the app in front through UI Automation, the Windows twin of the
// Mac's Accessibility calls: the control under a point (for snapping marks),
// the focused element (password fields, selected text), a browser's address.
// Each call sets up COM on its own thread; a 0.4 s timeout keeps a hung app
// from stalling Navi, like the Mac's AX messaging timeout.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>   // `interface` and COM basics, which WIN32_LEAN_AND_MEAN leaves out
#include <uiautomation.h>
#include <wrl/client.h>
#include <string.h>
#include <wctype.h>
#include <vector>
#include <algorithm>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;

static IUIAutomation *automation() {
    static IUIAutomation *uia = nullptr;
    static SRWLOCK lock = SRWLOCK_INIT;
    HRESULT init = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    (void)init;
    AcquireSRWLockExclusive(&lock);
    if (!uia) {
        if (SUCCEEDED(CoCreateInstance(__uuidof(CUIAutomation8), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&uia))) ||
            SUCCEEDED(CoCreateInstance(__uuidof(CUIAutomation), nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&uia)))) {
            ComPtr<IUIAutomation2> two;
            if (SUCCEEDED(uia->QueryInterface(IID_PPV_ARGS(&two)))) {
                two->put_ConnectionTimeout(400);
                two->put_TransactionTimeout(400);
            }
        }
    }
    ReleaseSRWLockExclusive(&lock);
    return uia;
}

static void copy(BSTR s, uint16_t *out, int32_t capacity) {
    if (!out || capacity <= 0) return;
    out[0] = 0;
    if (!s) return;
    int32_t n = (int32_t)SysStringLen(s);
    if (n > capacity - 1) n = capacity - 1;
    memcpy(out, s, n * sizeof(uint16_t));
    out[n] = 0;
}

static bool has(IUIAutomationElement *el, PROPERTYID id) {
    VARIANT v;
    VariantInit(&v);
    bool yes = SUCCEEDED(el->GetCurrentPropertyValue(id, &v)) && v.vt == VT_BOOL && v.boolVal == VARIANT_TRUE;
    VariantClear(&v);
    return yes;
}

/// Type, name (else help text) and whether it can be pressed; the bounds are filled in by the caller.
static void describe(IUIAutomationElement *el, NWElement &e) {
    CONTROLTYPEID type = 0;
    el->get_CurrentControlType(&type);
    e.controlType = type;
    BSTR name = nullptr;
    if (SUCCEEDED(el->get_CurrentName(&name))) { copy(name, e.name, 128); SysFreeString(name); }
    if (!e.name[0]) {
        BSTR help = nullptr;
        if (SUCCEEDED(el->get_CurrentHelpText(&help))) { copy(help, e.name, 128); SysFreeString(help); }
    }
    e.pressable = has(el, UIA_IsInvokePatternAvailablePropertyId) || has(el, UIA_IsSelectionItemPatternAvailablePropertyId)
        || has(el, UIA_IsTogglePatternAvailablePropertyId) || has(el, UIA_IsExpandCollapsePatternAvailablePropertyId) ? 1 : 0;
}

extern "C" int32_t nw_uia_chain(int32_t x, int32_t y, NWElement *out, int32_t capacity) {
    IUIAutomation *uia = automation();
    if (!uia) return 0;
    ComPtr<IUIAutomationElement> el;
    POINT p = {x, y};
    if (FAILED(uia->ElementFromPoint(p, &el)) || !el) return 0;
    ComPtr<IUIAutomationTreeWalker> walker;
    uia->get_ControlViewWalker(&walker);
    int32_t n = 0;
    while (el && n < capacity) {
        NWElement &e = out[n];
        memset(&e, 0, sizeof(e));
        RECT r = {};
        el->get_CurrentBoundingRectangle(&r);
        e.left = r.left; e.top = r.top; e.right = r.right; e.bottom = r.bottom;
        describe(el.Get(), e);
        n++;
        if (!walker) break;
        ComPtr<IUIAutomationElement> parent;
        if (FAILED(walker->GetParentElement(el.Get(), &parent))) break;
        el = parent;
    }
    return n;
}

extern "C" int32_t nw_uia_under(int32_t x, int32_t y, NWElement *out, int32_t capacity, int32_t budgetMs) {
    IUIAutomation *uia = automation();
    if (!uia || capacity <= 0) return 0;
    POINT p = {x, y};
    HWND hit = WindowFromPoint(p);
    HWND top = hit ? GetAncestor(hit, GA_ROOT) : nullptr;
    ComPtr<IUIAutomationElement> window;
    if (!top || FAILED(uia->ElementFromHandle((UIA_HWND)top, &window)) || !window) return 0;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(&walker)) || !walker) return 0;
    ULONGLONG deadline = GetTickCount64() + (ULONGLONG)budgetMs;
    ComPtr<IUIAutomationElement> frontier[64], next[64];
    int fn = 1, n = 0, checked = 0;
    frontier[0] = window;
    while (fn > 0 && checked < capacity && GetTickCount64() < deadline) {
        int nn = 0;
        for (int i = 0; i < fn && checked < capacity; i++) {
            ComPtr<IUIAutomationElement> c;
            walker->GetFirstChildElement(frontier[i].Get(), &c);
            while (c && checked < capacity && GetTickCount64() < deadline) {
                checked++;
                RECT r = {};
                c->get_CurrentBoundingRectangle(&r);
                bool empty = r.right <= r.left && r.bottom <= r.top;   // a container with no frame: open it
                bool holds = x >= r.left - 1 && x <= r.right + 1 && y >= r.top - 1 && y <= r.bottom + 1;
                if (!empty && holds && n < capacity) {
                    NWElement &e = out[n++];
                    memset(&e, 0, sizeof(e));
                    e.left = r.left; e.top = r.top; e.right = r.right; e.bottom = r.bottom;
                    describe(c.Get(), e);
                }
                if ((empty || holds) && nn < 64) next[nn++] = c;
                ComPtr<IUIAutomationElement> sibling;
                if (FAILED(walker->GetNextSiblingElement(c.Get(), &sibling))) break;
                c = sibling;
            }
        }
        for (int i = 0; i < nn; i++) frontier[i] = next[i];
        for (int i = nn; i < fn; i++) frontier[i].Reset();
        fn = nn;
    }
    return n;
}

/// A menu title as compared: no '&' marks (but "&&" is '&'), nothing after a tab, no trailing
/// "..." or "…", trimmed, lower case.
static void menuKey(const wchar_t *s, wchar_t *out, int capacity) {
    int n = 0;
    for (const wchar_t *p = s; *p && *p != L'\t' && n < capacity - 1; p++) {
        if (*p == L'&') { if (p[1] == L'&') { out[n++] = L'&'; p++; } continue; }
        out[n++] = towlower(*p);
    }
    while (n > 0 && (out[n - 1] == L' ' || out[n - 1] == L'.' || out[n - 1] == 0x2026)) n--;
    int start = 0;
    while (start < n && out[start] == L' ') start++;
    if (start > 0) memmove(out, out + start, (n - start) * sizeof(wchar_t));
    out[n - start] = 0;
}

/// The first item among `parent`'s descendants of control type `type` whose name matches `want`.
static bool findNamed(IUIAutomation *uia, IUIAutomationElement *parent, CONTROLTYPEID type, const wchar_t *want, NWElement *out) {
    VARIANT v;
    VariantInit(&v);
    v.vt = VT_I4;
    v.lVal = type;
    ComPtr<IUIAutomationCondition> cond;
    if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &cond))) return false;
    ComPtr<IUIAutomationElementArray> all;
    if (FAILED(parent->FindAll(TreeScope_Descendants, cond.Get(), &all)) || !all) return false;
    int count = 0;
    all->get_Length(&count);
    for (int i = 0; i < count && i < 400; i++) {
        ComPtr<IUIAutomationElement> e;
        if (FAILED(all->GetElement(i, &e)) || !e) continue;
        BSTR name = nullptr;
        if (FAILED(e->get_CurrentName(&name)) || !name) continue;
        wchar_t key[256];
        menuKey(name, key, 256);
        SysFreeString(name);
        if (wcscmp(key, want) != 0) continue;
        RECT r = {};
        e->get_CurrentBoundingRectangle(&r);
        if (r.right - r.left <= 1 || r.bottom - r.top <= 1) continue;   // a closed menu's items have no size
        memset(out, 0, sizeof(*out));
        out->left = r.left; out->top = r.top; out->right = r.right; out->bottom = r.bottom;
        describe(e.Get(), *out);
        return true;
    }
    return false;
}

extern "C" int32_t nw_uia_menu_item(void *hwnd, const uint16_t *name, int32_t inBar, NWElement *out) {
    IUIAutomation *uia = automation();
    if (!uia || !name) return 0;
    wchar_t want[256];
    menuKey((const wchar_t *)name, want, 256);
    if (inBar) {
        ComPtr<IUIAutomationElement> window;
        if (!hwnd || FAILED(uia->ElementFromHandle((UIA_HWND)hwnd, &window)) || !window) return 0;
        return findNamed(uia, window.Get(), UIA_MenuItemControlTypeId, want, out) ? 1 : 0;
    }
    // Open menus are windows of their own, at the top of the desktop.
    ComPtr<IUIAutomationElement> root;
    if (FAILED(uia->GetRootElement(&root)) || !root) return 0;
    VARIANT v;
    VariantInit(&v);
    v.vt = VT_I4;
    v.lVal = UIA_MenuControlTypeId;
    ComPtr<IUIAutomationCondition> isMenu;
    if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &isMenu))) return 0;
    ComPtr<IUIAutomationElementArray> menus;
    if (FAILED(root->FindAll(TreeScope_Children, isMenu.Get(), &menus)) || !menus) return 0;
    int count = 0;
    menus->get_Length(&count);
    for (int i = 0; i < count; i++) {
        ComPtr<IUIAutomationElement> m;
        if (SUCCEEDED(menus->GetElement(i, &m)) && m && findNamed(uia, m.Get(), UIA_MenuItemControlTypeId, want, out)) return 1;
    }
    // Some apps hang their open menu under the window instead.
    ComPtr<IUIAutomationElement> window;
    if (hwnd && SUCCEEDED(uia->ElementFromHandle((UIA_HWND)hwnd, &window)) && window) {
        ComPtr<IUIAutomationElementArray> inner;
        if (SUCCEEDED(window->FindAll(TreeScope_Descendants, isMenu.Get(), &inner)) && inner) {
            int k = 0;
            inner->get_Length(&k);
            for (int i = 0; i < k; i++) {
                ComPtr<IUIAutomationElement> m;
                if (SUCCEEDED(inner->GetElement(i, &m)) && m && findNamed(uia, m.Get(), UIA_MenuItemControlTypeId, want, out)) return 1;
            }
        }
    }
    return 0;
}

struct ListWindows { DWORD pid; std::vector<std::pair<HWND, LONG>> found; };

static BOOL CALLBACK collectWindows(HWND hwnd, LPARAM data) {
    ListWindows *w = (ListWindows *)data;
    DWORD pid = 0;
    GetWindowThreadProcessId(hwnd, &pid);
    RECT r;
    if (pid == w->pid && IsWindowVisible(hwnd) && GetWindowRect(hwnd, &r) && r.right > r.left && r.bottom > r.top)
        w->found.push_back({hwnd, (r.right - r.left) * (r.bottom - r.top)});
    return TRUE;
}

extern "C" int32_t nw_uia_list_rows(int32_t pid, int32_t left, int32_t top, int32_t right, int32_t bottom,
                                    NWElement *out, int32_t capacity, int32_t budgetMs) {
    IUIAutomation *uia = automation();
    if (!uia || capacity <= 0) return 0;
    ListWindows windows = {(DWORD)pid};
    EnumWindows(collectWindows, (LPARAM)&windows);
    // Pop-ups (an open list is often a window of its own) before the big windows, which can use up the budget.
    std::sort(windows.found.begin(), windows.found.end(), [](auto &a, auto &b) { return a.second < b.second; });
    ULONGLONG deadline = GetTickCount64() + (ULONGLONG)budgetMs;
    CONTROLTYPEID types[] = {UIA_ListItemControlTypeId, UIA_MenuItemControlTypeId, UIA_DataItemControlTypeId, UIA_TreeItemControlTypeId};
    std::vector<ComPtr<IUIAutomationCondition>> conds;
    for (CONTROLTYPEID t : types) {
        VARIANT v;
        VariantInit(&v);
        v.vt = VT_I4;
        v.lVal = t;
        ComPtr<IUIAutomationCondition> c;
        if (SUCCEEDED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, v, &c))) conds.push_back(c);
    }
    std::vector<IUIAutomationCondition *> raw;
    for (auto &c : conds) raw.push_back(c.Get());
    ComPtr<IUIAutomationCondition> anyRow;
    if (raw.empty() || FAILED(uia->CreateOrConditionFromNativeArray(raw.data(), (int)raw.size(), &anyRow))) return 0;
    int32_t n = 0;
    for (auto &win : windows.found) {
        if (GetTickCount64() > deadline || n >= capacity) break;
        RECT wr;
        GetWindowRect(win.first, &wr);
        if (wr.right < left || wr.left > right || wr.bottom < top || wr.top > bottom) continue;
        ComPtr<IUIAutomationElement> root;
        if (FAILED(uia->ElementFromHandle((UIA_HWND)win.first, &root)) || !root) continue;
        ComPtr<IUIAutomationElementArray> rows;
        if (FAILED(root->FindAll(TreeScope_Descendants, anyRow.Get(), &rows)) || !rows) continue;
        int count = 0;
        rows->get_Length(&count);
        for (int i = 0; i < count && n < capacity && i < 2000; i++) {
            if ((i & 63) == 0 && GetTickCount64() > deadline) break;
            ComPtr<IUIAutomationElement> e;
            if (FAILED(rows->GetElement(i, &e)) || !e) continue;
            RECT r = {};
            e->get_CurrentBoundingRectangle(&r);
            if (r.right - r.left <= 1 || r.bottom - r.top <= 1) continue;   // a closed list's rows have no size
            if (r.right < left || r.left > right || r.bottom < top || r.top > bottom) continue;
            NWElement &o = out[n++];
            memset(&o, 0, sizeof(o));
            o.left = r.left; o.top = r.top; o.right = r.right; o.bottom = r.bottom;
            describe(e.Get(), o);
        }
    }
    return n;
}

extern "C" void nw_uia_warm(void *hwnd) {
    IUIAutomation *uia = automation();
    if (!uia || !hwnd) return;
    ComPtr<IUIAutomationElement> window;
    if (FAILED(uia->ElementFromHandle((UIA_HWND)hwnd, &window)) || !window) return;
    ComPtr<IUIAutomationTreeWalker> walker;
    ComPtr<IUIAutomationElement> first;
    if (SUCCEEDED(uia->get_ControlViewWalker(&walker)) && walker) walker->GetFirstChildElement(window.Get(), &first);
}

extern "C" int32_t nw_uia_focused(int32_t *isPassword, uint16_t *selected, int32_t capacity) {
    *isPassword = 0;
    if (selected && capacity > 0) selected[0] = 0;
    IUIAutomation *uia = automation();
    if (!uia) return 0;
    ComPtr<IUIAutomationElement> el;
    if (FAILED(uia->GetFocusedElement(&el)) || !el) return 0;
    BOOL password = FALSE;
    el->get_CurrentIsPassword(&password);
    *isPassword = password ? 1 : 0;
    if (password || !selected) return 1;   // never read anything near a password
    ComPtr<IUIAutomationTextPattern> text;
    if (SUCCEEDED(el->GetCurrentPatternAs(UIA_TextPatternId, IID_PPV_ARGS(&text))) && text) {
        ComPtr<IUIAutomationTextRangeArray> ranges;
        int count = 0;
        if (SUCCEEDED(text->GetSelection(&ranges)) && ranges && SUCCEEDED(ranges->get_Length(&count)) && count > 0) {
            ComPtr<IUIAutomationTextRange> range;
            BSTR s = nullptr;
            if (SUCCEEDED(ranges->GetElement(0, &range)) && SUCCEEDED(range->GetText(2000, &s))) {
                copy(s, selected, capacity);
                SysFreeString(s);
            }
        }
    }
    return 1;
}

extern "C" int32_t nw_uia_address(void *hwnd, uint16_t *out, int32_t capacity) {
    if (out && capacity > 0) out[0] = 0;
    IUIAutomation *uia = automation();
    if (!uia) return 0;
    ComPtr<IUIAutomationElement> window;
    if (FAILED(uia->ElementFromHandle((UIA_HWND)hwnd, &window)) || !window) return 0;
    // Chrome, Edge, Brave: "Address and search bar"; Firefox: the URL bar's edit.
    VARIANT editType;
    VariantInit(&editType);
    editType.vt = VT_I4;
    editType.lVal = UIA_EditControlTypeId;
    ComPtr<IUIAutomationCondition> isEdit;
    if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, editType, &isEdit))) return 0;
    ComPtr<IUIAutomationElementArray> edits;
    if (FAILED(window->FindAll(TreeScope_Descendants, isEdit.Get(), &edits)) || !edits) return 0;
    int count = 0;
    edits->get_Length(&count);
    for (int i = 0; i < count && i < 40; i++) {
        ComPtr<IUIAutomationElement> e;
        if (FAILED(edits->GetElement(i, &e))) continue;
        BSTR name = nullptr;
        e->get_CurrentName(&name);
        bool address = name && (wcsstr(name, L"ddress") || wcsstr(name, L"URL") || wcsstr(name, L"enter address"));
        if (name) SysFreeString(name);
        if (!address) continue;
        ComPtr<IUIAutomationValuePattern> value;
        BSTR v = nullptr;
        if (SUCCEEDED(e->GetCurrentPatternAs(UIA_ValuePatternId, IID_PPV_ARGS(&value))) && value && SUCCEEDED(value->get_CurrentValue(&v))) {
            copy(v, out, capacity);
            SysFreeString(v);
            return 1;
        }
    }
    return 0;
}
