// Running a program in a pseudo-console (ConPTY), for `claude setup-token`, which wants a
// terminal: wide enough that the token it prints stays on one line, its output read here,
// and its input left open and silent (a closed input reads as the user giving up).
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <stdlib.h>
#include <string.h>
#include "NaviWinGfx.h"

struct NWPty {
    HPCON console;
    HANDLE inWrite, outRead;
    PROCESS_INFORMATION process;
    LPPROC_THREAD_ATTRIBUTE_LIST attributes;
};

extern "C" void *nw_pty_start(const uint16_t *commandLine, const uint16_t *environment, const uint16_t *directory, int16_t columns) {
    HANDLE inRead = nullptr, inWrite = nullptr, outRead = nullptr, outWrite = nullptr;
    if (!CreatePipe(&inRead, &inWrite, nullptr, 0)) return nullptr;
    if (!CreatePipe(&outRead, &outWrite, nullptr, 0)) { CloseHandle(inRead); CloseHandle(inWrite); return nullptr; }
    HPCON console = nullptr;
    COORD size = { columns, 60 };
    if (FAILED(CreatePseudoConsole(size, inRead, outWrite, 0, &console))) {
        CloseHandle(inRead); CloseHandle(inWrite); CloseHandle(outRead); CloseHandle(outWrite);
        return nullptr;
    }
    // The console has its own copies now.
    CloseHandle(inRead);
    CloseHandle(outWrite);

    SIZE_T bytes = 0;
    InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
    LPPROC_THREAD_ATTRIBUTE_LIST attributes = (LPPROC_THREAD_ATTRIBUTE_LIST)malloc(bytes);
    if (!attributes || !InitializeProcThreadAttributeList(attributes, 1, 0, &bytes) ||
        !UpdateProcThreadAttribute(attributes, 0, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE, console, sizeof(console), nullptr, nullptr)) {
        if (attributes) free(attributes);
        ClosePseudoConsole(console); CloseHandle(inWrite); CloseHandle(outRead);
        return nullptr;
    }
    STARTUPINFOEXW startup = {};
    startup.StartupInfo.cb = sizeof(startup);
    startup.lpAttributeList = attributes;
    // The pseudo-console's handles, not Navi's own (redirected when it's run from a script).
    startup.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    size_t n = wcslen((const wchar_t *)commandLine);
    wchar_t *line = (wchar_t *)calloc(n + 1, sizeof(wchar_t));
    memcpy(line, commandLine, n * sizeof(wchar_t));
    PROCESS_INFORMATION process = {};
    BOOL ok = CreateProcessW(nullptr, line, nullptr, nullptr, FALSE,
                             EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT,
                             (LPVOID)environment, (LPCWSTR)directory, &startup.StartupInfo, &process);
    free(line);
    if (!ok) {
        DeleteProcThreadAttributeList(attributes); free(attributes);
        ClosePseudoConsole(console); CloseHandle(inWrite); CloseHandle(outRead);
        return nullptr;
    }
    NWPty *pty = (NWPty *)calloc(1, sizeof(NWPty));
    pty->console = console;
    pty->inWrite = inWrite;
    pty->outRead = outRead;
    pty->process = process;
    pty->attributes = attributes;
    return pty;
}

extern "C" int32_t nw_pty_read(void *handle, uint8_t *buffer, int32_t capacity) {
    NWPty *pty = (NWPty *)handle;
    if (!pty) return -1;
    DWORD available = 0;
    if (!PeekNamedPipe(pty->outRead, nullptr, 0, nullptr, &available, nullptr)) return -1;
    if (available == 0) return WaitForSingleObject(pty->process.hProcess, 0) == WAIT_OBJECT_0 ? -1 : 0;
    DWORD got = 0;
    if (!ReadFile(pty->outRead, buffer, (DWORD)capacity < available ? (DWORD)capacity : available, &got, nullptr)) return -1;
    return (int32_t)got;
}

extern "C" int32_t nw_pty_running(void *handle) {
    NWPty *pty = (NWPty *)handle;
    return pty && WaitForSingleObject(pty->process.hProcess, 0) == WAIT_TIMEOUT ? 1 : 0;
}

extern "C" void nw_pty_stop(void *handle) {
    NWPty *pty = (NWPty *)handle;
    if (!pty) return;
    if (WaitForSingleObject(pty->process.hProcess, 0) == WAIT_TIMEOUT) TerminateProcess(pty->process.hProcess, 1);
    ClosePseudoConsole(pty->console);
    CloseHandle(pty->inWrite);
    CloseHandle(pty->outRead);
    CloseHandle(pty->process.hProcess);
    CloseHandle(pty->process.hThread);
    DeleteProcThreadAttributeList(pty->attributes);
    free(pty->attributes);
    free(pty);
}
