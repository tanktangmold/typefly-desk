// 测试专用：把测试程序开在一个用户看不到的桌面上（同一个登录会话，另一个 desktop 对象），不占用户的屏幕、不抢前台。
//   hiddesk run  <desktop> <命令行>   在那个桌面上开程序，等它退出（返回它的退出码）
//   hiddesk list <desktop> <输出文件>  那个桌面上可见窗口里标题带 AGT- 的（只写测试网页的标题）
//   hiddesk check <输出文件>           在用户的桌面上：测试窗口有几个、前台是不是测试窗口（只写数字，不写标题）
// 用 -mwindows 编译：自己没有窗口，也没有黑框。
#include <windows.h>
#include <stdio.h>
#include <wchar.h>

static HDESK Desk(const wchar_t *name) {
  HDESK d = OpenDesktopW(name, 0, FALSE, GENERIC_ALL);
  if (!d) d = CreateDesktopW(name, NULL, NULL, 0, GENERIC_ALL, NULL);
  return d;
}
static int IsTestProc(DWORD pid) {
  int r = 0; HANDLE p = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!p) return 0;
  wchar_t path[1024]; DWORD n = 1024;
  if (QueryFullProcessImageNameW(p, 0, path, &n)) r = wcsstr(path, L"\\TypeflyTest\\") != NULL;
  CloseHandle(p); return r;
}
static int IsTestWin(HWND h) {
  wchar_t t[512]; GetWindowTextW(h, t, 512);
  DWORD pid = 0; GetWindowThreadProcessId(h, &pid);
  return wcsstr(t, L"AGT-") != NULL || IsTestProc(pid);
}
static int testCount;
static BOOL CALLBACK CountCb(HWND h, LPARAM l) { if (IsWindowVisible(h) && IsTestWin(h)) testCount++; return TRUE; }
static FILE *listOut;
static BOOL CALLBACK ListCb(HWND h, LPARAM l) {
  wchar_t t[512]; if (!IsWindowVisible(h) || !GetWindowTextW(h, t, 512) || !wcsstr(t, L"AGT-")) return TRUE;
  fwprintf(listOut, L"%ls\n", t); return TRUE;
}
int WINAPI wWinMain(HINSTANCE a, HINSTANCE b, PWSTR cmd, int show) {
  int argc; wchar_t **argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (argc >= 4 && !wcscmp(argv[1], L"run")) {
    HDESK d = Desk(argv[2]); if (!d) return 90;
    // 命令行 = 第三个参数之后的原文
    const wchar_t *p = GetCommandLineW(); int skip = 3, q = 0;
    while (*p && skip) { if (*p == L'"') q = !q; else if (*p == L' ' && !q) { while (*p == L' ') p++; skip--; continue; } p++; }
    wchar_t line[8192]; wcsncpy(line, p, 8191); line[8191] = 0;
    wchar_t deskName[300]; swprintf(deskName, 300, L"WinSta0\\%ls", argv[2]);
    STARTUPINFOW si = { sizeof si }; si.lpDesktop = deskName; si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_SHOWNOACTIVATE;
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(NULL, line, NULL, NULL, FALSE, CREATE_NO_WINDOW, NULL, NULL, &si, &pi)) return 91;
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD code = 0; GetExitCodeProcess(pi.hProcess, &code);
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess); CloseDesktop(d);
    return (int)code;
  }
  if (argc >= 4 && !wcscmp(argv[1], L"list")) {
    HDESK d = OpenDesktopW(argv[2], 0, FALSE, DESKTOP_READOBJECTS | DESKTOP_ENUMERATE);
    listOut = _wfopen(argv[3], L"w, ccs=UTF-8"); if (!listOut) return 92;
    if (d) { EnumDesktopWindows(d, ListCb, 0); CloseDesktop(d); } else fwprintf(listOut, L"(no desktop)\n");
    fclose(listOut); return 0;
  }
  if (argc >= 3 && !wcscmp(argv[1], L"check")) {
    EnumWindows(CountCb, 0);
    HWND fg = GetForegroundWindow();
    FILE *f = _wfopen(argv[2], L"w"); if (!f) return 92;
    fprintf(f, "testwins=%d fgtest=%d\n", testCount, fg ? IsTestWin(fg) : 0);
    fclose(f); return 0;
  }
  return 2;
}
