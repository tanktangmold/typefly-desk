using System.Runtime.InteropServices;

namespace TypeflyGuide;

/// 双击 Ctrl：叫向导（和 Ctrl+Alt+G 一样：短按开、关、收起放下；第二下按住不放就是说话）。
/// 只看 Ctrl 和「中间有没有按别的键」，不记下按了什么键；别的程序模拟出来的按键不算
internal sealed class DoubleCtrl
{
    public const int TapMs = 300;    // 一下要短：按着超过这么久就是在用组合键或者按着不放
    public const int GapMs = 350;    // 两下之间
    /// 选中了文字时输入法接手（翻译选中的字）：它认出同一下双击后 Set 这个事件，向导等一小会儿，收到了就不打开
    public const string ClaimEvent = @"Local\Typefly.DoubleCtrl.Claimed";
    public const int ClaimWaitMs = 150;
    /// 这一下 Ctrl 按下是一轮新的开始（不是第二下、不是按着的重复）：清掉上一轮留下的「已接手」
    public bool Started { get; private set; }

    /// 等输入法说「我接手了」：ms 内收到就 true；用完清掉
    public static bool ClaimedWithin(EventWaitHandle ev, int ms)
    {
        bool got = ev.WaitOne(ms);
        ev.Reset();
        return got;
    }
    private long firstDownAt, firstUpAt;
    private bool down, clean, second;

    /// 喂一个按键事件；返回 true = 这是双击的第二下按下去了
    public bool Feed(int vk, bool isDown, long now, bool mouseHeld = false)
    {
        bool ctrl = vk is 0x11 or 0xA2 or 0xA3;
        Started = false;
        if (!ctrl)
        {
            if (isDown) { clean = false; firstUpAt = 0; }
            return false;
        }
        if (isDown)
        {
            if (down) return false;   // 按着不放的自动重复
            down = true;
            if (firstUpAt > 0 && clean && now - firstUpAt <= GapMs)
            {
                firstUpAt = 0;
                second = true;
                return true;
            }
            firstDownAt = now;
            firstUpAt = 0;
            clean = true;
            Started = true;
            return false;
        }
        down = false;
        if (second) { second = false; clean = false; return false; }
        firstUpAt = clean && !mouseHeld && now - firstDownAt <= TapMs ? now : 0;
        return false;
    }

    // ── 一直开着的键盘监听（只在后台程序里装）──
    private static IntPtr hook;
    private static Native.HookProc? proc;
    private static readonly DoubleCtrl shared = new();
    public static Action? Pressed;
    private static EventWaitHandle? claim;

    public static void Install()
    {
        if (hook != IntPtr.Zero) return;
        try { claim = new EventWaitHandle(false, EventResetMode.ManualReset, ClaimEvent); }
        catch (Exception e) { Log.Write($"双击 Ctrl：输入法接手的信号开不了（{e.Message}），双击就只开向导"); }
        proc = Proc;
        hook = Native.SetWindowsHookEx(Native.WH_KEYBOARD_LL, proc, Native.GetModuleHandle(null), 0);
        if (hook == IntPtr.Zero) Log.Write($"双击 Ctrl：装不上键盘监听（{Marshal.GetLastWin32Error()}），用 Ctrl+Alt+G");
    }

    private static IntPtr Proc(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0)
        {
            int msg = (int)wParam;
            var info = Marshal.PtrToStructure<Native.KBDLLHOOKSTRUCT>(lParam);
            bool injected = (info.flags & 0x10) != 0;
            if (!injected && msg is 0x0100 or 0x0104 or 0x0101 or 0x0105)
            {
                bool isDown = msg is 0x0100 or 0x0104;
                bool mouse = Control.MouseButtons != MouseButtons.None;
                bool hit = shared.Feed((int)info.vkCode, isDown, Environment.TickCount64, mouse);
                if (shared.Started) claim?.Reset();   // 很快，不会拖慢打字
                if (hit && Pressed is { } p) Task.Run(() => Decide(p));   // 等信号放在钩子外面
            }
        }
        return Native.CallNextHookEx(hook, code, wParam, lParam);
    }

    /// 双击了：选中了文字时输入法会在约 150 毫秒内接手（翻译）；没接手才打开向导（第二下还按着就是说话）
    private static void Decide(Action p)
    {
        if (claim != null && ClaimedWithin(claim, ClaimWaitMs))
        {
            Log.Write("双击 Ctrl：输入法接手了（翻译选中的字），向导不打开");
            return;
        }
        Program.Ui.BeginInvoke(p);
    }
}
