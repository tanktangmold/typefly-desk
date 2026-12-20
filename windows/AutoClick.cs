using System.Runtime.InteropServices;

namespace TypeflyGuide;

/// 向导自己发出去的按键、点击、滚轮。鼠标不动：点、选、填字、滚动先用 UI Automation 叫控件自己做（UiaActions.cs），
/// 这里是做不到时的办法：在你看着的那个框里粘贴（Ctrl+A、Ctrl+V，只在那个窗口在最前面时用）；
/// 很多网页的「按钮」只是一块有点击事件的区域，UI Automation 叫不动：直接往窗口里送「按下、松开」的消息；
/// 不支持 UI Automation 滚动的窗口：往窗口里送滚轮消息。送消息不动鼠标，窗口在后面、被挡住也行。
/// 向导发出的按键带记号 'TYGD'，向导的监听认得出来，不会当成你按的。
/// 用管理员权限开的窗口 Windows 不让普通程序往里送东西（UIPI），那种一步要你自己做。
internal static class AutoClick
{
    public static readonly IntPtr Marker = new(0x54594744);

    /// 一次滚几格（一格 120）
    public const int Notches = 5;

    /// 往 window 里 at 这个位置（屏幕像素）送几格滚轮：down 看下面，up 看上面，right 看右边，left 看左边
    public static async Task PostWheelAsync(IntPtr window, Point at, string direction, CancellationToken ct = default)
    {
        var target = Native.DeepChildAt(window, at);
        bool horizontal = direction is "left" or "right";
        int delta = direction is "down" or "left" ? -120 : 120;
        var wParam = (IntPtr)(delta << 16);
        var lParam = (IntPtr)((at.Y << 16) | (at.X & 0xFFFF));
        for (int i = 0; i < Notches; i++)
        {
            if (ct.IsCancellationRequested) break;
            Native.PostMessage(target, horizontal ? Native.WM_MOUSEHWHEEL : Native.WM_MOUSEWHEEL, wParam, lParam);
            await Task.Delay(45, CancellationToken.None);
        }
    }

    /// 「点」一下 window 里 at 这个位置（屏幕像素）：往那里的子窗口送移过去、按下、松开的消息，鼠标不动。
    /// 那个位置不在窗口里、或者那个程序的缩放跟屏幕对不上（老程序，Windows 替它换算坐标，位置会错）就不送
    public static async Task<bool> PostClickAsync(IntPtr window, Point at, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        if (window == IntPtr.Zero || !Native.VisibleBounds(window).Contains(at)) return false;
        var target = Native.DeepChildAt(window, at);
        if (target == IntPtr.Zero) return false;
        uint dpi = Native.GetDpiForWindow(target);
        int screenDpi = (int)Math.Round(Native.ScaleAt(at) * 96);
        if (dpi != 0 && Math.Abs((int)dpi - screenDpi) > 2)
        {
            Log.Write($"点：不送（程序按 {dpi} dpi，屏幕 {screenDpi} dpi）");
            return false;
        }
        var pt = new Native.POINT { X = at.X, Y = at.Y };
        Native.ScreenToClient(target, ref pt);
        var lp = (IntPtr)(((pt.Y & 0xFFFF) << 16) | (pt.X & 0xFFFF));
        ct.ThrowIfCancellationRequested();
        Native.PostMessage(target, Native.WM_MOUSEMOVE, IntPtr.Zero, lp);
        await Task.Delay(40, ct);
        ct.ThrowIfCancellationRequested();
        // Do not start a click after cancellation. Always send the release for
        // a down already dispatched so the target's input state stays balanced.
        Native.PostMessage(target, Native.WM_LBUTTONDOWN, (IntPtr)Native.MK_LBUTTON, lp);
        await Task.Delay(70);
        Native.PostMessage(target, Native.WM_LBUTTONUP, IntPtr.Zero, lp);
        return true;
    }

    /// 选中框里全部的字，粘贴剪贴板（框里原来的字换成剪贴板里的）
    public static void SelectAllAndPaste()
    {
        Chord(Native.VK_A);
        Chord(Native.VK_V);
    }

    /// 按一个键（窗口在最前面时）：先按下 Ctrl、Shift、Alt，再按那个键
    public static void Press(KeyPress k)
    {
        if (k.Ctrl) Key(Native.VK_CONTROL, false);
        if (k.Shift) Key(0x10, false);
        if (k.Alt) Key(0x12, false);
        Key(k.Vk, false);
        Key(k.Vk, true);
        if (k.Alt) Key(0x12, true);
        if (k.Shift) Key(0x10, true);
        if (k.Ctrl) Key(Native.VK_CONTROL, true);
    }

    /// 往在后面的窗口里送一个键（按下、字符、松开的消息），送到那个窗口里有光标的那一块。带 Ctrl、Alt、Shift 的送不了
    public static async Task<bool> PostKeyAsync(IntPtr window, KeyPress k, Point? at, CancellationToken ct = default)
    {
        ct.ThrowIfCancellationRequested();
        if (window == IntPtr.Zero || k.Ctrl || k.Alt || k.Shift) return false;
        var target = Native.FocusOf(window);
        if (target == IntPtr.Zero && at is { } p) target = Native.DeepChildAt(window, p);
        if (target == IntPtr.Zero) target = window;
        uint scan = Native.MapVirtualKey((uint)k.Vk, 0);
        var down = (IntPtr)(1 | (scan << 16) | (k.Extended ? 1u << 24 : 0));
        var up = (IntPtr)(unchecked((int)(1 | (scan << 16) | (k.Extended ? 1u << 24 : 0) | 0xC0000000)));
        ct.ThrowIfCancellationRequested();
        Native.PostMessage(target, Native.WM_KEYDOWN, (IntPtr)k.Vk, down);
        // Chromium 的网页窗口自己会把按键翻成字符：再送 WM_CHAR 就打两遍（Enter 换两行、数字重复）
        if (k.Char is { } c && !Native.ClassName(target).StartsWith("Chrome_", StringComparison.Ordinal))
            Native.PostMessage(target, 0x0102, (IntPtr)c, down);   // WM_CHAR
        await Task.Delay(40);
        Native.PostMessage(target, 0x0101, (IntPtr)k.Vk, up);   // WM_KEYUP
        return true;
    }

    /// 关掉开着的下拉列表
    public static void PressEscape()
    {
        Key(Native.VK_ESCAPE, false);
        Key(Native.VK_ESCAPE, true);
    }

    private static void Chord(int vk)
    {
        Key(Native.VK_CONTROL, false);
        Key(vk, false);
        Key(vk, true);
        Key(Native.VK_CONTROL, true);
    }

    private static readonly int InputSize = Marshal.SizeOf<Native.INPUT>();

    public static int RealKeys;   // 测试记数：真的往前台发了几次按键（SendInput）

    private static void Key(int vk, bool up)
    {
        if (!up) Interlocked.Increment(ref RealKeys);
        var input = new Native.INPUT
        {
            type = Native.INPUT_KEYBOARD,
            u = new Native.InputUnion { ki = new Native.KEYBDINPUT { wVk = (ushort)vk, dwFlags = up ? Native.KEYEVENTF_KEYUP : 0, dwExtraInfo = Marker } },
        };
        if (Native.SendInput(1, new[] { input }, InputSize) == 0) Log.Write($"发不出按键：{Marshal.GetLastWin32Error()}");
    }
}

/// 向导开着时听你自己的点击、滚轮和 Esc（只在向导开着时装上；不看按的是哪个键，也不记）
internal sealed class Hooks
{
    private IntPtr mouse, keyboard;
    private Native.HookProc? mouseProc, keyProc;

    public Action<Point>? Clicked;
    public Action<Point>? Wheeled;
    public Action? Escape;
    /// 你自己按了别的键（只给键码，不记下来）：向导在操作时用来「你在操作，我先停下」
    public Action<int>? KeyDown;

    /// 你最后一次自己按键、按鼠标的时间（Environment.TickCount64）：向导做了一步以后跳出来的窗口才跟过去，你自己切过去的不跟
    public static long LastUserInput;

    private const int WM_RBUTTONDOWN = 0x0204, WM_MBUTTONDOWN = 0x0207;

    public void Install()
    {
        if (mouse != IntPtr.Zero) return;
        mouseProc = MouseProc;
        keyProc = KeyProc;
        var module = Native.GetModuleHandle(null);
        mouse = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, mouseProc, module, 0);
        keyboard = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, keyProc, module, 0);
        if (mouse == IntPtr.Zero || keyboard == IntPtr.Zero) Log.Write($"装不上鼠标、键盘监听：{Marshal.GetLastWin32Error()}");
    }

    public void Remove()
    {
        if (mouse != IntPtr.Zero) Native.UnhookWindowsHookEx(mouse);
        if (keyboard != IntPtr.Zero) Native.UnhookWindowsHookEx(keyboard);
        mouse = keyboard = IntPtr.Zero;
    }

    private IntPtr MouseProc(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0)
        {
            var info = Marshal.PtrToStructure<Native.MSLLHOOKSTRUCT>(lParam);
            if (info.dwExtraInfo != AutoClick.Marker)
            {
                int msg = (int)wParam;
                var p = new Point(info.pt.X, info.pt.Y);
                if (msg is Native.WM_LBUTTONDOWN or WM_RBUTTONDOWN or WM_MBUTTONDOWN) LastUserInput = Environment.TickCount64;
                if (msg == Native.WM_LBUTTONDOWN && Clicked is { } click) Program.Ui.BeginInvoke(() => click(p));
                else if (msg is Native.WM_MOUSEWHEEL or Native.WM_MOUSEHWHEEL && Wheeled is { } wheel) Program.Ui.BeginInvoke(() => wheel(p));
            }
        }
        return Native.CallNextHookEx(mouse, code, wParam, lParam);
    }

    private IntPtr KeyProc(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0 && (int)wParam is Native.WM_KEYDOWN or Native.WM_SYSKEYDOWN)
        {
            var info = Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(lParam);
            if (info.dwExtraInfo != AutoClick.Marker)
            {
                LastUserInput = Environment.TickCount64;
                if (info.vkCode == Native.VK_ESCAPE && Escape is { } esc) Program.Ui.BeginInvoke(esc);
                else if (KeyDown is { } key) { int vk = (int)info.vkCode; Program.Ui.BeginInvoke(() => key(vk)); }
            }
        }
        return Native.CallNextHookEx(keyboard, code, wParam, lParam);
    }
}
