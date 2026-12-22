/*
 * winmm proxy for Steam under Wine on macOS.
 *
 * Steam's browser process (steamwebhelper.exe without --type=) renders black under Wine's
 * Mac driver unless Chromium composites in-process. Steam ignores unknown -cef-* flags and
 * restores modified Steam files, so this DLL, loaded only for steamwebhelper.exe through a
 * per-app DLL override, appends --in-process-gpu to the command line that GetCommandLineW
 * returns. Every winmm export is forwarded to Wine's real winmm (copied as winmm_orig.dll).
 *
 * Build: x86_64-w64-mingw32-clang -shared -O2 -o winmm.dll winmm_proxy.c winmm.def
 */
#include <windows.h>
#include <wchar.h>

static WCHAR *new_cmdline;

static void patch_to_return(void *fn, void *value)
{
    /* mov rax, imm64 ; ret */
    unsigned char code[11] = { 0x48, 0xB8, 0,0,0,0,0,0,0,0, 0xC3 };
    DWORD old;
    memcpy(code + 2, &value, sizeof(value));
    if (fn && VirtualProtect(fn, sizeof(code), PAGE_EXECUTE_READWRITE, &old))
    {
        memcpy(fn, code, sizeof(code));
        VirtualProtect(fn, sizeof(code), old, &old);
        FlushInstructionCache(GetCurrentProcess(), fn, sizeof(code));
    }
}

static void add_in_process_gpu(void)
{
    WCHAR exe[MAX_PATH];
    const WCHAR *cmd = GetCommandLineW(), *name;
    size_t len;

    if (!GetModuleFileNameW(NULL, exe, MAX_PATH)) return;
    name = wcsrchr(exe, L'\\');
    name = name ? name + 1 : exe;
    if (_wcsicmp(name, L"steamwebhelper.exe")) return;   /* only Steam's browser */
    if (wcsstr(cmd, L"--type=")) return;                  /* not its child processes */
    if (wcsstr(cmd, L"--in-process-gpu")) return;

    len = wcslen(cmd) + 32;
    new_cmdline = HeapAlloc(GetProcessHeap(), 0, len * sizeof(WCHAR));
    if (!new_cmdline) return;
    wcscpy(new_cmdline, cmd);
    wcscat(new_cmdline, L" --in-process-gpu");

    patch_to_return(GetProcAddress(GetModuleHandleW(L"kernelbase.dll"), "GetCommandLineW"), new_cmdline);
    patch_to_return(GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetCommandLineW"), new_cmdline);
}

BOOL WINAPI DllMain(HINSTANCE inst, DWORD reason, void *reserved)
{
    if (reason == DLL_PROCESS_ATTACH)
    {
        DisableThreadLibraryCalls(inst);
        add_in_process_gpu();
    }
    return TRUE;
}
