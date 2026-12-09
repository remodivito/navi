// The Windows shell for errands: the installed apps as the Start menu lists them
// (Store apps included), showing a file selected in Explorer, launching an app,
// and a reminder as a scheduled Windows notification.
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <ole2.h>
#include <shlobj.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <knownfolders.h>
#include <propkey.h>
#include <roapi.h>
#include <winstring.h>
#include <wrl/client.h>
#include <windows.ui.notifications.h>
#include <windows.data.xml.dom.h>
#include <appmodel.h>
#include <string.h>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;
namespace WUN = ABI::Windows::UI::Notifications;
namespace XML = ABI::Windows::Data::Xml::Dom;

static void comUp() { HRESULT hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED); (void)hr; }

extern "C" int32_t nw_apps(uint16_t *out, int32_t capacity) {
    if (!out || capacity <= 0) return E_INVALIDARG;
    out[0] = 0;
    comUp();
    ComPtr<IShellItem> folder;
    HRESULT hr = SHGetKnownFolderItem(FOLDERID_AppsFolder, KF_FLAG_DEFAULT, nullptr, IID_PPV_ARGS(&folder));
    if (FAILED(hr)) return hr;
    ComPtr<IEnumShellItems> items;
    if (FAILED(hr = folder->BindToHandler(nullptr, BHID_EnumItems, IID_PPV_ARGS(&items)))) return hr;
    int32_t at = 0;
    ComPtr<IShellItem> item;
    while (items->Next(1, &item, nullptr) == S_OK) {
        PWSTR name = nullptr, parsing = nullptr;
        if (SUCCEEDED(item->GetDisplayName(SIGDN_NORMALDISPLAY, &name)) && SUCCEEDED(item->GetDisplayName(SIGDN_PARENTRELATIVEPARSING, &parsing))) {
            size_t n = wcslen(name), p = wcslen(parsing);
            if (at + (int32_t)(n + p + 2) < capacity - 1) {
                for (size_t i = 0; i < n; i++) out[at++] = (uint16_t)name[i];
                out[at++] = L'\t';
                for (size_t i = 0; i < p; i++) out[at++] = (uint16_t)parsing[i];
                out[at++] = L'\n';
            }
        }
        CoTaskMemFree(name);
        CoTaskMemFree(parsing);
        item.Reset();
    }
    out[at] = 0;
    return S_OK;
}

extern "C" int32_t nw_reveal(const uint16_t *path) {
    comUp();
    PIDLIST_ABSOLUTE pidl = ILCreateFromPathW((PCWSTR)path);
    if (!pidl) return E_FAIL;
    HRESULT hr = SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0);
    ILFree(pidl);
    return hr;
}

extern "C" int32_t nw_launch_app(const uint16_t *parsing, const uint16_t *argument) {
    comUp();
    // An app from the Apps folder opens through the shell, as the Start menu opens it.
    wchar_t target[2048] = L"shell:AppsFolder\\";
    size_t at = wcslen(target);
    for (const uint16_t *c = parsing; *c && at < 2047; c++) target[at++] = (wchar_t)*c;
    target[at] = 0;
    HINSTANCE r = ShellExecuteW(nullptr, L"open", target, (PCWSTR)argument, nullptr, SW_SHOWNORMAL);
    return (INT_PTR)r > 32 ? 0 : (int32_t)(INT_PTR)r;
}

static HRESULT factory(const wchar_t *cls, REFIID iid, void **out) {
    HSTRING_HEADER header;
    HSTRING name;
    HRESULT hr = WindowsCreateStringReference(cls, (UINT32)wcslen(cls), &header, &name);
    if (FAILED(hr)) return hr;
    return RoGetActivationFactory(name, iid, out);
}

static HRESULT activate(const wchar_t *cls, IInspectable **out) {
    HSTRING_HEADER header;
    HSTRING name;
    HRESULT hr = WindowsCreateStringReference(cls, (UINT32)wcslen(cls), &header, &name);
    if (FAILED(hr)) return hr;
    return RoActivateInstance(name, out);
}

extern "C" int32_t nw_schedule_toast(const uint16_t *xml, int64_t unixSeconds) {
    HRESULT init = RoInitialize(RO_INIT_MULTITHREADED);
    (void)init;
    // Only a packaged app has the identity Windows needs to hold a notification for it.
    UINT32 length = 0;
    if (GetCurrentPackageFullName(&length, nullptr) == APPMODEL_ERROR_NO_PACKAGE) return HRESULT_FROM_WIN32(APPMODEL_ERROR_NO_PACKAGE);

    ComPtr<IInspectable> docInspectable;
    HRESULT hr = activate(RuntimeClass_Windows_Data_Xml_Dom_XmlDocument, &docInspectable);
    if (FAILED(hr)) return hr;
    ComPtr<XML::IXmlDocument> doc;
    ComPtr<XML::IXmlDocumentIO> io;
    if (FAILED(hr = docInspectable.As(&doc)) || FAILED(hr = docInspectable.As(&io))) return hr;
    HSTRING text = nullptr;
    if (FAILED(hr = WindowsCreateString((PCWSTR)xml, (UINT32)wcslen((PCWSTR)xml), &text))) return hr;
    hr = io->LoadXml(text);
    WindowsDeleteString(text);
    if (FAILED(hr)) return hr;

    ComPtr<WUN::IScheduledToastNotificationFactory> scheduled;
    if (FAILED(hr = factory(RuntimeClass_Windows_UI_Notifications_ScheduledToastNotification, IID_PPV_ARGS(&scheduled)))) return hr;
    ABI::Windows::Foundation::DateTime when;
    when.UniversalTime = (unixSeconds + 11644473600LL) * 10000000LL;   // 100 ns ticks since 1601
    ComPtr<WUN::IScheduledToastNotification> toast;
    if (FAILED(hr = scheduled->CreateScheduledToastNotification(doc.Get(), when, &toast))) return hr;

    ComPtr<WUN::IToastNotificationManagerStatics> manager;
    if (FAILED(hr = factory(RuntimeClass_Windows_UI_Notifications_ToastNotificationManager, IID_PPV_ARGS(&manager)))) return hr;
    ComPtr<WUN::IToastNotifier> notifier;
    if (FAILED(hr = manager->CreateToastNotifier(&notifier))) return hr;
    // Notifications off for Navi (by the user, a policy, or Windows): it would never show.
    WUN::NotificationSetting setting = WUN::NotificationSetting_Enabled;
    if (SUCCEEDED(notifier->get_Setting(&setting)) && setting != WUN::NotificationSetting_Enabled) return 2;
    return notifier->AddToSchedule(toast.Get());
}

extern "C" int32_t nw_pick_files(void *owner, int32_t folders, uint16_t *out, int32_t capacity) {
    if (!out || capacity <= 0) return E_INVALIDARG;
    out[0] = 0;
    comUp();
    ComPtr<IFileOpenDialog> dialog;
    HRESULT hr = CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog));
    if (FAILED(hr)) return hr;
    FILEOPENDIALOGOPTIONS options = 0;
    dialog->GetOptions(&options);
    options |= FOS_ALLOWMULTISELECT | FOS_FORCEFILESYSTEM | FOS_PATHMUSTEXIST | FOS_NOCHANGEDIR;
    if (folders) options |= FOS_PICKFOLDERS; else options |= FOS_FILEMUSTEXIST;
    dialog->SetOptions(options);
    dialog->SetTitle(folders ? L"Add folders to Navi" : L"Add files to Navi");
    dialog->SetOkButtonLabel(L"Add");
    hr = dialog->Show((HWND)owner);
    if (hr == HRESULT_FROM_WIN32(ERROR_CANCELLED)) return 1;
    if (FAILED(hr)) return hr;
    ComPtr<IShellItemArray> items;
    if (FAILED(hr = dialog->GetResults(&items))) return hr;
    DWORD count = 0;
    items->GetCount(&count);
    int32_t at = 0;
    for (DWORD i = 0; i < count; i++) {
        ComPtr<IShellItem> item;
        PWSTR path = nullptr;
        if (FAILED(items->GetItemAt(i, &item)) || FAILED(item->GetDisplayName(SIGDN_FILESYSPATH, &path))) continue;
        size_t n = wcslen(path);
        if (at + (int32_t)n + 2 < capacity) {
            for (size_t j = 0; j < n; j++) out[at++] = (uint16_t)path[j];
            out[at++] = L'\n';
        }
        CoTaskMemFree(path);
    }
    out[at] = 0;
    return 0;
}

extern "C" int32_t nw_make_shortcut(const uint16_t *link, const uint16_t *target, const uint16_t *description) {
    comUp();
    ComPtr<IShellLinkW> shortcut;
    HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&shortcut));
    if (FAILED(hr)) return hr;
    shortcut->SetPath((PCWSTR)target);
    if (description) shortcut->SetDescription((PCWSTR)description);
    ComPtr<IPersistFile> file;
    if (FAILED(hr = shortcut.As(&file))) return hr;
    return file->Save((PCWSTR)link, TRUE);
}
