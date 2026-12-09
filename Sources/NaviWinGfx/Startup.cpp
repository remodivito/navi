// Opening at login when Navi is installed as an MSIX package: its startup task
// (declared in the manifest, on by default), read and switched through WinRT.
// Unpackaged builds use the Run key instead (Tray.swift's LoginItem).
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <appmodel.h>
#include <roapi.h>
#include <winstring.h>
#include <wrl/client.h>
#include <windows.applicationmodel.h>
#include "NaviWinGfx.h"

using Microsoft::WRL::ComPtr;
namespace AM = ABI::Windows::ApplicationModel;
namespace WF = ABI::Windows::Foundation;

extern "C" int32_t nw_is_packaged(void) {
    UINT32 length = 0;
    return GetCurrentPackageFullName(&length, nullptr) == ERROR_INSUFFICIENT_BUFFER ? 1 : 0;
}

/// Waits for a WinRT async operation (they finish quickly here), up to 5 s.
template <class Op> static bool wait(Op *op) {
    ComPtr<WF::IAsyncInfo> info;
    if (FAILED(op->QueryInterface(IID_PPV_ARGS(&info)))) return false;
    for (int i = 0; i < 500; i++) {
        AsyncStatus status;
        if (FAILED(info->get_Status(&status))) return false;
        if (status == AsyncStatus::Completed) return true;
        if (status != AsyncStatus::Started) return false;
        Sleep(10);
    }
    return false;
}

static ComPtr<AM::IStartupTask> task(const wchar_t *id) {
    HRESULT init = RoInitialize(RO_INIT_MULTITHREADED);
    (void)init;
    HSTRING_HEADER h1, h2;
    HSTRING cls, name;
    const wchar_t *className = L"Windows.ApplicationModel.StartupTask";
    if (FAILED(WindowsCreateStringReference(className, (UINT32)wcslen(className), &h1, &cls)) ||
        FAILED(WindowsCreateStringReference(id, (UINT32)wcslen(id), &h2, &name))) return nullptr;
    ComPtr<AM::IStartupTaskStatics> statics;
    if (FAILED(RoGetActivationFactory(cls, IID_PPV_ARGS(&statics)))) return nullptr;
    ComPtr<WF::IAsyncOperation<AM::StartupTask *>> op;
    if (FAILED(statics->GetAsync(name, &op)) || !wait(op.Get())) return nullptr;
    ComPtr<AM::IStartupTask> t;
    op->GetResults(&t);
    return t;
}

extern "C" int32_t nw_startup_state(const uint16_t *taskId) {
    ComPtr<AM::IStartupTask> t = task((const wchar_t *)taskId);
    if (!t) return -1;
    AM::StartupTaskState state;
    if (FAILED(t->get_State(&state))) return -1;
    return (int32_t)state;   // 0 disabled, 1 disabled by user, 2 enabled, 3 disabled by policy, 4 enabled by policy
}

extern "C" int32_t nw_startup_set(const uint16_t *taskId, int32_t on) {
    ComPtr<AM::IStartupTask> t = task((const wchar_t *)taskId);
    if (!t) return -1;
    if (!on) return SUCCEEDED(t->Disable()) ? 0 : -1;
    ComPtr<WF::IAsyncOperation<AM::StartupTaskState>> op;
    if (FAILED(t->RequestEnableAsync(&op)) || !wait(op.Get())) return -1;
    AM::StartupTaskState state;
    op->GetResults(&state);
    return (int32_t)state;
}
