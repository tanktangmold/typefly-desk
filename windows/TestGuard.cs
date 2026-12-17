using System.Runtime.InteropServices;

namespace TypeflyGuide;

/// 测试（--self-test、--e2e）跑着的时候，你一动真的鼠标或键盘，测试马上整个停下：
/// 写下「user is using the PC」（外面的脚本据此关掉测试的 Edge、等你下次停手再跑），然后退出。
/// 测试自己模拟的点击和按键（带「模拟」标记）不算
internal static class TestGuard
{
    private static IntPtr mouse, keyboard;
    private static Native.HookProc? mouseProc, keyProc;
    private static string dir = "";
    private static long startedAt;
    private static int fired;

    public static void Install(string outDir)
    {
        dir = outDir;
        startedAt = Environment.TickCount64;
        mouseProc = (code, w, l) =>
        {
            if (code >= 0)
            {
                var info = Marshal.PtrToStructure<Native.MSLLHOOKSTRUCT>(l);
                if ((info.flags & 0x01) == 0 && info.dwExtraInfo != AutoClick.Marker) UserCame("mouse");   // LLMHF_INJECTED
            }
            return Native.CallNextHookEx(mouse, code, w, l);
        };
        keyProc = (code, w, l) =>
        {
            if (code >= 0)
            {
                var info = Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(l);
                if ((info.flags & 0x10) == 0 && info.dwExtraInfo != AutoClick.Marker) UserCame("key");      // LLKHF_INJECTED
            }
            return Native.CallNextHookEx(keyboard, code, w, l);
        };
        var module = Native.GetModuleHandle(null);
        mouse = Native.SetWindowsHookEx(Native.WH_MOUSE_LL, mouseProc, module, 0);
        keyboard = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, keyProc, module, 0);
        Log.Write(mouse != IntPtr.Zero && keyboard != IntPtr.Zero ? "测试：你一动鼠标键盘就停" : "测试：装不上「你一动就停」的监听");
    }

    private static void UserCame(string what)
    {
        if (Environment.TickCount64 - startedAt < 1500) return;   // 刚开始那一下（启动测试时的余波）不算
        if (Interlocked.Exchange(ref fired, 1) != 0) return;
        try
        {
            Log.Write($"测试：你动了{(what == "mouse" ? "鼠标" : "键盘")}，测试停下");
            foreach (var f in new[] { "result.txt", "selftest.txt" })
                File.AppendAllText(Path.Combine(dir, f), "\nuser is using the PC: aborted\n");
        }
        catch { }
        Environment.Exit(3);
    }
}
