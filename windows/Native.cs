using System.Runtime.InteropServices;
using System.Text;

namespace TypeflyGuide;

internal static class Native
{
    public const int WM_HOTKEY = 0x0312, WM_NCHITTEST = 0x0084, HTCLIENT = 1, HTCAPTION = 2;
    public const int MOD_ALT = 0x1, MOD_CONTROL = 0x2, MOD_NOREPEAT = 0x4000;
    public const int WH_KEYBOARD_LL = 13, WH_MOUSE_LL = 14;
    public const int WM_KEYDOWN = 0x0100, WM_SYSKEYDOWN = 0x0104, WM_LBUTTONDOWN = 0x0201;
    public const int VK_ESCAPE = 0x1B, VK_CONTROL = 0x11, VK_A = 0x41, VK_V = 0x56;
    public const int WS_POPUP = unchecked((int)0x80000000), WS_CAPTION = 0x00C00000;
    public const uint GW_OWNER = 4;
    public const int WM_MOUSEWHEEL = 0x020A, WM_MOUSEHWHEEL = 0x020E, WM_MOUSEMOVE = 0x0200, WM_LBUTTONUP = 0x0202, MK_LBUTTON = 1;
    public const uint CWP_SKIPINVISIBLE = 1, CWP_SKIPTRANSPARENT = 4;
    public const int WS_EX_TOPMOST = 0x8, WS_EX_TRANSPARENT = 0x20, WS_EX_TOOLWINDOW = 0x80, WS_EX_LAYERED = 0x80000,
                     WS_EX_NOACTIVATE = 0x08000000;
    public const uint WDA_EXCLUDEFROMCAPTURE = 0x11;
    public static readonly IntPtr HWND_TOPMOST = new(-1);
    public const uint SWP_NOSIZE = 0x1, SWP_NOMOVE = 0x2, SWP_NOZORDER = 0x4, SWP_NOACTIVATE = 0x10;
    public const int SW_HIDE = 0, SW_SHOWNOACTIVATE = 4;
    public const int GA_ROOT = 2;
    public const uint MONITOR_DEFAULTTONEAREST = 2;

    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int X, Y; }
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)] public struct SIZE { public int cx, cy; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT { public POINT pt; public uint mouseData, flags, time; public IntPtr dwExtraInfo; }

    [StructLayout(LayoutKind.Sequential)]
    public struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public IntPtr dwExtraInfo; }

    public delegate IntPtr HookProc(int code, IntPtr wParam, IntPtr lParam);
    public delegate bool EnumWindowsProc(IntPtr hwnd, IntPtr lParam);

    [DllImport("user32.dll", SetLastError = true)] public static extern bool RegisterHotKey(IntPtr hWnd, int id, int mods, int vk);
    [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
    [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr SetWindowsHookEx(int idHook, HookProc fn, IntPtr hMod, uint threadId);
    [DllImport("user32.dll")] public static extern bool UnhookWindowsHookEx(IntPtr hhk);
    [DllImport("user32.dll")] public static extern IntPtr CallNextHookEx(IntPtr hhk, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string? name);

    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT p);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, int flags);
    [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr OpenInputDesktop(uint flags, bool inherit, uint access);
    [DllImport("user32.dll")] private static extern bool SwitchDesktop(IntPtr desktop);
    [DllImport("user32.dll")] private static extern bool CloseDesktop(IntPtr desktop);

    [DllImport("user32.dll")] private static extern IntPtr GetThreadDesktop(uint threadId);
    [DllImport("kernel32.dll")] private static extern uint GetCurrentThreadId();
    [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)] private static extern bool GetUserObjectInformationW(IntPtr obj, int index, System.Text.StringBuilder? info, int length, out int needed);
    private static string DesktopName(IntPtr d)
    {
        var sb = new System.Text.StringBuilder(256);
        return d != IntPtr.Zero && GetUserObjectInformationW(d, 2 /* UOI_NAME */, sb, sb.Capacity * 2, out _) ? sb.ToString() : "";
    }
    /// 这个程序是不是开在你正在看的那个桌面上（测试开在隐藏桌面上时是 false）
    public static bool OnInputDesktop(bool requireDefault = false)
    {
        var input = OpenInputDesktop(0, false, 0x0001 /* DESKTOP_READOBJECTS */);
        if (input == IntPtr.Zero) return false;
        try
        {
            string active = DesktopName(input), caller = DesktopName(GetThreadDesktop(GetCurrentThreadId()));
            return requireDefault
                ? active.Equals("Default", StringComparison.OrdinalIgnoreCase) && active.Equals(caller, StringComparison.OrdinalIgnoreCase)
                : active == caller;
        }
        finally { CloseDesktop(input); }
    }

    /// 电脑锁着（或者在登录 / UAC 那一屏）：不能替你做事
    public static bool Locked()
    {
        var d = OpenInputDesktop(0, false, 0x0100 /* DESKTOP_SWITCHDESKTOP */);
        if (d == IntPtr.Zero) return true;
        try { return !SwitchDesktop(d); }
        finally { CloseDesktop(d); }
    }
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassName(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowText(IntPtr hWnd, StringBuilder sb, int max);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc fn, IntPtr lParam);
    [DllImport("user32.dll")] public static extern bool EnumChildWindows(IntPtr parent, EnumWindowsProc fn, IntPtr lParam);
    [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr hWnd, uint cmd);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll")] public static extern uint GetDpiForWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr ChildWindowFromPointEx(IntPtr parent, POINT p, uint flags);
    [DllImport("user32.dll")] public static extern bool ScreenToClient(IntPtr hWnd, ref POINT p);
    [DllImport("user32.dll")] public static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int cmd);
    [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint affinity);
    [DllImport("user32.dll")] public static extern bool GetCursorPos(out POINT p);
    [DllImport("user32.dll")] public static extern bool AllowSetForegroundWindow(int pid);
    [DllImport("user32.dll")] public static extern bool GetWindowDisplayAffinity(IntPtr hWnd, out uint affinity);
    [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);
    public const int WM_MOUSEACTIVATE = 0x0021, MA_ACTIVATE = 1, MA_NOACTIVATE = 3;
    public const int WM_RBUTTONUP = 0x0205, WM_NCLBUTTONDOWN = 0x00A1, WM_NCLBUTTONDBLCLK = 0x00A3, WM_ENTERSIZEMOVE = 0x0231, WM_EXITSIZEMOVE = 0x0232, WM_CAPTURECHANGED = 0x0215;
    [DllImport("user32.dll")] public static extern IntPtr SetCapture(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ReleaseCapture();
    [DllImport("user32.dll")] public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);
    [DllImport("user32.dll", EntryPoint = "SetCursorPos")] private static extern bool SetCursorPosRaw(int x, int y);
    public static bool SetCursorPos(int x, int y) => OnInputDesktop() ? SetCursorPosRaw(x, y) : (Interlocked.Increment(ref BlockedInputs) > 0 && false);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromPoint(POINT pt, uint flags);
    [DllImport("shcore.dll")] public static extern int GetDpiForMonitor(IntPtr hmon, int type, out uint dpiX, out uint dpiY);

    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out int value, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out RECT value, int size);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    public struct BLENDFUNCTION { public byte BlendOp, BlendFlags, SourceConstantAlpha, AlphaFormat; }

    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool UpdateLayeredWindow(IntPtr hwnd, IntPtr hdcDst, ref POINT pptDst, ref SIZE psize, IntPtr hdcSrc,
        ref POINT pptSrc, int crKey, ref BLENDFUNCTION pblend, int dwFlags);
    [DllImport("user32.dll")] public static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern int ReleaseDC(IntPtr hWnd, IntPtr hDC);
    [DllImport("gdi32.dll")] public static extern IntPtr CreateCompatibleDC(IntPtr hDC);
    [DllImport("gdi32.dll")] public static extern bool DeleteDC(IntPtr hdc);
    [DllImport("gdi32.dll")] public static extern IntPtr SelectObject(IntPtr hDC, IntPtr h);
    [DllImport("gdi32.dll")] public static extern bool DeleteObject(IntPtr h);

    [DllImport("kernel32.dll")] public static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)] public static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll", SetLastError = true)]
    public static extern bool GetTokenInformation(IntPtr token, int cls, out int info, int len, out int retLen);

    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize, dwTime; }
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO info);

    // MARK: SendInput（x64 布局：INPUT 40 字节）

    public const uint INPUT_MOUSE = 0, INPUT_KEYBOARD = 1;
    public const uint MOUSEEVENTF_LEFTDOWN = 0x0002, MOUSEEVENTF_LEFTUP = 0x0004, MOUSEEVENTF_WHEEL = 0x0800, MOUSEEVENTF_HWHEEL = 0x1000;
    public const uint KEYEVENTF_KEYUP = 0x0002;

    [StructLayout(LayoutKind.Sequential)]
    public struct MOUSEINPUT { public int dx, dy; public uint mouseData, dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Sequential)]
    public struct KEYBDINPUT { public ushort wVk, wScan; public uint dwFlags, time; public IntPtr dwExtraInfo; }
    [StructLayout(LayoutKind.Explicit)]
    public struct InputUnion { [FieldOffset(0)] public MOUSEINPUT mi; [FieldOffset(0)] public KEYBDINPUT ki; }
    [StructLayout(LayoutKind.Sequential)]
    public struct INPUT { public uint type; public InputUnion u; }

    [DllImport("user32.dll", SetLastError = true, EntryPoint = "SendInput")] private static extern uint SendInputRaw(uint n, INPUT[] inputs, int size);
    /// 真按键、真鼠标只在你看得见的那个桌面上发：测试在隐藏桌面上跑时一律不发（发出去会落到你正在用的屏幕上）
    public static uint SendInput(uint n, INPUT[] inputs, int size)
    {
        if (!OnInputDesktop()) { Interlocked.Increment(ref BlockedInputs); return 0; }
        return SendInputRaw(n, inputs, size);
    }
    public static int BlockedInputs;

    // MARK: 小工具

    public static string ClassName(IntPtr h)
    {
        var sb = new StringBuilder(256);
        return GetClassName(h, sb, sb.Capacity) > 0 ? sb.ToString() : "";
    }

    public static string WindowText(IntPtr h)
    {
        var sb = new StringBuilder(512);
        return GetWindowText(h, sb, sb.Capacity) > 0 ? sb.ToString() : "";
    }

    public static uint ProcessOf(IntPtr h)
    {
        GetWindowThreadProcessId(h, out var pid);
        return pid;
    }

    /// 窗口看得见的边框（去掉 Windows 10/11 四周看不见的拖动边）
    public static Rectangle VisibleBounds(IntPtr h)
    {
        if (DwmGetWindowAttribute(h, 9, out RECT r, Marshal.SizeOf<RECT>()) == 0 && r.Right > r.Left)
            return Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
        return GetWindowRect(h, out r) ? Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom) : Rectangle.Empty;
    }

    /// 被系统藏起来的窗口（别的桌面上的、挂起的商店应用）
    public static bool IsCloaked(IntPtr h) => DwmGetWindowAttribute(h, 14, out int v, sizeof(int)) == 0 && v != 0;

    public static void RoundCorners(IntPtr hwnd)
    {
        try { int pref = 2; DwmSetWindowAttribute(hwnd, 33, ref pref, sizeof(int)); } catch { }
    }

    /// 这个点所在屏幕的缩放（1 = 100%）
    public static float ScaleAt(Point p)
    {
        try
        {
            var mon = MonitorFromPoint(new POINT { X = p.X, Y = p.Y }, MONITOR_DEFAULTTONEAREST);
            if (GetDpiForMonitor(mon, 0, out var dpi, out _) == 0 && dpi > 0) return dpi / 96f;
        }
        catch { }
        return 1;
    }

    /// 屏幕上这个点归哪个顶层窗口
    public static IntPtr RootAt(Point p)
    {
        var h = WindowFromPoint(new POINT { X = p.X, Y = p.Y });
        return h == IntPtr.Zero ? IntPtr.Zero : GetAncestor(h, GA_ROOT);
    }

    public static IntPtr RootOf(IntPtr h) => h == IntPtr.Zero ? IntPtr.Zero : GetAncestor(h, GA_ROOT);

    /// root 这个顶层窗口是 window 自己，或者是它弹出来的（对话框、菜单、下拉列表）。
    /// 同一个程序的别的普通窗口（你开的另一个浏览器窗口）不算
    public static bool BelongsTo(IntPtr root, IntPtr window)
    {
        if (root == IntPtr.Zero || window == IntPtr.Zero) return false;
        if (root == window || GetWindow(root, GW_OWNER) == window) return true;
        if (ProcessOf(root) != ProcessOf(window)) return false;
        int style = GetWindowLong(root, -16);
        return (style & WS_POPUP) != 0 && (style & WS_CAPTION) != WS_CAPTION;
    }

    private static readonly HashSet<string> ShellClasses = new()
    {
        "Shell_TrayWnd", "Shell_SecondaryTrayWnd", "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland",
        "Windows.UI.Core.CoreWindow", "XamlExplorerHostIslandWindow", "#32768", "Progman", "WorkerW", "ForegroundStaging",
        "MultitaskingViewFrame", "TaskListThumbnailWnd", "Xaml_WindowedPopupClass",
    };

    /// 任务栏、开始菜单、托盘、右键菜单、桌面这类系统的东西（不是你在用的程序窗口）
    public static bool IsShellWindow(IntPtr h) => ShellClasses.Contains(ClassName(h));

    /// 最上面的那个程序窗口（看得见、没最小化、有一定大小、不是工具窗口、不是系统的东西、不是向导自己的）
    public static IntPtr TopAppWindow(uint me)
    {
        IntPtr found = IntPtr.Zero;
        EnumWindows((h, _) =>
        {
            if (!IsWindowVisible(h) || IsIconic(h) || IsCloaked(h) || ProcessOf(h) == me || IsShellWindow(h)) return true;
            if ((GetWindowLong(h, -20) & WS_EX_TOOLWINDOW) != 0) return true;
            var r = VisibleBounds(h);
            if (r.Width < 160 || r.Height < 120) return true;
            found = h;
            return false;
        }, IntPtr.Zero);
        return found;
    }

    /// 窗口里这个位置上最里面的子窗口（窗口被挡住时也找得到：不看前面挡着谁）
    [DllImport("user32.dll")] public static extern uint MapVirtualKey(uint code, uint mapType);

    [StructLayout(LayoutKind.Sequential)]
    private struct GUITHREADINFO
    {
        public int cbSize, flags;
        public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
        public RECT rcCaret;
    }
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint thread, ref GUITHREADINFO info);

    /// 这个窗口那个线程里有光标（焦点）的那一块子窗口（窗口在后面时也记着）；不在这个窗口里就是 0
    public static IntPtr FocusOf(IntPtr window)
    {
        uint thread = GetWindowThreadProcessId(window, out _);
        var info = new GUITHREADINFO { cbSize = Marshal.SizeOf<GUITHREADINFO>() };
        if (thread == 0 || !GetGUIThreadInfo(thread, ref info) || info.hwndFocus == IntPtr.Zero) return IntPtr.Zero;
        return info.hwndFocus == window || IsChild(window, info.hwndFocus) ? info.hwndFocus : IntPtr.Zero;
    }
    [DllImport("user32.dll")] private static extern bool IsChild(IntPtr parent, IntPtr child);

    public static IntPtr DeepChildAt(IntPtr root, Point screen)
    {
        var h = root;
        for (int i = 0; i < 12; i++)
        {
            var pt = new POINT { X = screen.X, Y = screen.Y };
            ScreenToClient(h, ref pt);
            var child = ChildWindowFromPointEx(h, pt, CWP_SKIPINVISIBLE | CWP_SKIPTRANSPARENT);
            if (child == IntPtr.Zero || child == h) break;
            h = child;
        }
        return h;
    }

    /// 窗口整个被别的窗口挡住了（一点都露不出来）：浏览器这时不再画网页，截到的是挡住之前的样子
    public static bool FullyCovered(IntPtr window)
    {
        var r = VisibleBounds(window);
        if (r.Width < 8 || r.Height < 8) return true;
        const int n = 7;
        for (int i = 0; i < n; i++)
            for (int j = 0; j < n; j++)
            {
                var p = new Point(r.X + r.Width * (2 * i + 1) / (2 * n), r.Y + r.Height * (2 * j + 1) / (2 * n));
                if (BelongsTo(RootAt(p), window)) return false;
            }
        return true;
    }

    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW")]
    private static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll", EntryPoint = "SendMessageTimeoutW", CharSet = CharSet.Unicode)]
    private static extern IntPtr SendMessageTimeoutText(IntPtr hWnd, uint msg, IntPtr wParam, StringBuilder lParam, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] public static extern IntPtr GetParent(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vKey);
    [DllImport("user32.dll")] public static extern int GetDlgCtrlID(IntPtr hWnd);
    private const uint SMTO_ABORTIFHUNG = 2;

    /// 发一条消息等它回（对方卡住了就不等，最多 2 秒；没发成是 -1）
    public static long Send(IntPtr h, uint msg, long wParam, IntPtr lParam) =>
        SendMessageTimeout(h, msg, (IntPtr)wParam, lParam, SMTO_ABORTIFHUNG, 2000, out var r) == IntPtr.Zero ? -1 : (long)r;

    /// 发一条要回字的消息（比如 CB_GETLBTEXT）：Windows 自己的控件跨进程也能这样读
    public static string SendText(IntPtr h, uint msg, long wParam, int length)
    {
        var buffer = new StringBuilder(length + 1);
        return SendMessageTimeoutText(h, msg, (IntPtr)wParam, buffer, SMTO_ABORTIFHUNG, 2000, out _) == IntPtr.Zero ? "" : buffer.ToString();
    }

    /// 这个进程是不是用管理员权限跑的：向导点不了这种窗口（Windows 不让普通程序往里送点击）
    public static bool IsElevated(uint pid)
    {
        var p = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION
        if (p == IntPtr.Zero) return true;
        try
        {
            if (!OpenProcessToken(p, 0x0008, out var token)) return true;   // TOKEN_QUERY
            try { return GetTokenInformation(token, 20, out int elevated, sizeof(int), out _) && elevated != 0; }   // TokenElevation
            finally { CloseHandle(token); }
        }
        finally { CloseHandle(p); }
    }

    /// 用户多久没碰键盘鼠标了
    public static TimeSpan IdleTime()
    {
        var info = new LASTINPUTINFO { cbSize = (uint)Marshal.SizeOf<LASTINPUTINFO>() };
        return GetLastInputInfo(ref info) ? TimeSpan.FromMilliseconds(unchecked((uint)Environment.TickCount - info.dwTime)) : TimeSpan.Zero;
    }

    [DllImport("ntdll.dll")] private static extern int NtQueryInformationProcess(IntPtr process, int cls, IntPtr buffer, int length, out int returned);

    /// 一个进程的启动参数（读不到时 ""）：向导开自己的浏览器窗口时照着用同一个用户资料
    public static string CommandLineOf(uint pid)
    {
        var h = OpenProcess(0x1000, false, pid);   // PROCESS_QUERY_LIMITED_INFORMATION
        if (h == IntPtr.Zero) return "";
        var buf = Marshal.AllocHGlobal(65536);
        try
        {
            if (NtQueryInformationProcess(h, 60, buf, 65536, out _) != 0) return "";   // ProcessCommandLineInformation
            int len = Marshal.ReadInt16(buf);
            var text = Marshal.ReadIntPtr(buf, IntPtr.Size);   // UNICODE_STRING：Length、MaximumLength、（对齐）Buffer
            return text == IntPtr.Zero ? "" : Marshal.PtrToStringUni(text, len / 2);
        }
        catch { return ""; }
        finally { Marshal.FreeHGlobal(buf); CloseHandle(h); }
    }
}
