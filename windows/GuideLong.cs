using System.Diagnostics;
using System.Text;

namespace TypeflyGuide;

/// 长任务（0.10.0，和 Mac 0.18.0 一样）：先读完、拆清单、一条一条做。规则和数据在 LongTask.cs；这里是它在向导里怎么走。
/// 短任务不走这里（Ask 里 LongTask.Reason 没认出来、AI 也没说是长任务的，照旧走原来快的路）
internal sealed partial class Guide
{
    private LongTaskState? longTask;      // 正在做的长任务（没有就是短任务）
    private bool longEditing;             // 在改清单：输入框里打的是改过的清单
    private int? preparingLongItem;       // A pause here requires rechecking the target page, not running the previous goal.
    private LongTaskState? longResume;    // 点了「接着做」：这一次 Ask 用存下的清单

    // 测试用（--long-test）：假的屏幕（这个窗口里有哪些东西）、不真的点和填、假的浏览器（回来新窗口）、假的窗口句柄、
    // 只看一个窗口时也问「上次的长任务还没做完」、清单摆出来了、回到一个编号的页面时走的哪条路、现在的长任务
    public static Func<IntPtr, List<Item>>? ItemsForTest;
    public static bool FakeActionsForTest;
    public static Func<string, IntPtr>? OpenPageForTest;
    public static bool FakeWindowsForTest;
    public static bool OfferSavedForTest;
    public static Action? OnLongChecklistForTest;
    public static Action<LongMove, string>? OnLongMoveForTest;
    internal LongTaskState? LongForTest => longTask;
    internal IntPtr TaskWindowForTest => taskWindow;

    /// 换到另一个窗口接着做（回到编号的页面、新开的页面）
    private void SwitchTask(IntPtr w)
    {
        if (w == IntPtr.Zero || w == taskWindow) return;
        taskWindow = w;
        if (OnlyWindow != IntPtr.Zero) OnlyWindow = w;
        if (!FakeWindowsForTest) { try { screen = Screen.FromHandle(w); } catch { } }
        lastLookSig = "";
        lastLookHistory = -1;
    }

    /// 长任务开头：先把原文读完（只读），再问一次 AI 拆成清单，给你看
    private async void StartLong(string why)
    {
        if (!Active || pauseGate.Held) return;
        var ct = Restart();
        current = null;
        ClearPoint();
        Log.Write($"长任务（{why}）：先读完");
        var l = new LongTaskState { Goal = LongTask.Without(Attachments.Without(goalShown)), Mode = (int)Mode };
        longTask = l;
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.SetRun(false, 0, 0);
        panel.ShowBusy(L.T("长任务：先把要照着做的内容读完（只读，不点会改东西的）…"));
        EnsureTaskWindow();
        var w = taskWindow;
        var title = w != IntPtr.Zero ? ShortTitle(w) : "";
        var given = files.ToList();
        looking = true;
        try
        {
            foreach (var f in given)
                l.Labels.Add(new LongLabel { Kind = "file", N = l.Labels.Count(x => x.Kind == "file") + 1, Name = f.Name, Path = f.Path });
            var page = w == IntPtr.Zero ? null : await LongNote(w, ct: ct);
            ct.ThrowIfCancellationRequested();
            if (!Active || longTask != l) return;
            var named = page == null ? "" : page.Name.Length == 0 ? page.Title : page.Name;
            var g = await LongGather.GatherAsync(w, named.Length == 0 ? title : named, given, goalShown, ct);
            ct.ThrowIfCancellationRequested();
            if (!Active || longTask != l) return;
            if (g.Expanded.Count > 0 && l.Labels.FirstOrDefault(x => x.Kind != "file") is { } first) first.Expanded = g.Expanded.Take(4).ToList();
            l.Source = g.Text;
            l.SourceChars = g.Total;
            l.Origin = string.Join("\n", g.Origin);
            if (l.Source.Length == 0)
            {
                l.Source = l.Goal;
                l.SourceChars = l.Goal.Length;
                l.Origin = L.T("你写的要求");
            }
            Log.Write($"长任务：读了 {g.Total} 个字，{g.Origin.Count} 个出处");
            panel.ShowBusy(L.F("读完了（{0} 字），正在拆成一条一条的清单…", l.SourceChars));
            AskedAI++;
            var (items, summary) = await LongSplitter.SplitAsync(l.Goal, l.Source, l.Origin, l.Labels, ct);
            ct.ThrowIfCancellationRequested();
            if (!Active || longTask != l) return;
            l.Items = items.Count == 0 ? new List<LongItem> { new("", l.Goal, "") } : items;
            l.Summary = summary;
            l.Save();
            looking = false;
            Log.Write($"长任务：拆成 {l.Items.Count} 条");
            ShowLongChecklist();
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (!CurrentWork(ct) || longTask != l) return;
            looking = false;
            buddy.State = CursorBuddy.Mood.Idle;
            ShowError(e);
        }
    }

    /// 清单：开始 / 改清单 / 看原文。「帮我做」照「不回的时候」：直接做、倒计时
    private void ShowLongChecklist(bool allowAutomatic = true)
    {
        if (longTask is not { } l) return;
        buddy.State = CursorBuddy.Mood.Idle;
        panel.SetRun(false, 0, 0);
        var text = LongTask.ChecklistText(l) + "\n\n" + L.T("点「开始」一条一条做；「改清单」可以删、改、加。");
        panel.ShowCard(text, L.T("长任务 · 清单"), new (string, bool, Action)[]
        {
            (L.T("开始"), true, StartLongItems),
            (L.T("改清单"), false, EditLongChecklist),
            (L.T("看原文"), false, ShowLongSource),
        });
        if (panel.Collapsed) panel.Expand(false);
        OnLongChecklistForTest?.Invoke();
        if (allowAutomatic && Mode == GuideMode.Goal && !l.Started)
        {
            if (Prefs.AutoWait == 2 && AutoAnswers == null) { StartLongItems(); return; }
            if (Prefs.AutoWait == 1) panel.CountDown(L.T("开始"), AutoSeconds);
        }
        Waiting?.Invoke(panel.CurrentMessage);
    }

    private void EditLongChecklist()
    {
        if (longTask is not { } l) return;
        panel.StopCountdown();
        panel.EditField(LongTask.EditText(l), L.T("一行一条：去哪里 | 做什么 | 做成什么样（删一行就是删掉，加一行就是加），改好按回车"), L.T("长任务 · 清单"));
        longEditing = true;
    }

    private void LongEdited(string text)
    {
        longEditing = false;
        panel.SetFieldPrompt(null);
        if (longTask is not { } l) return;
        var open = l.Items.Where(i => i.Open).ToList();
        var edited = LongTask.ParseEdited(text, open);
        if (edited.Count > 0) l.Items = l.Items.Where(i => !i.Open).Concat(edited).ToList();
        Log.Write($"长任务：清单改过了，{l.Items.Count} 条");
        l.Save();
        panel.SetHeard(goalShown);
        ShowLongChecklist();
    }

    private void ShowLongSource()
    {
        if (longTask is not { } l) return;
        panel.StopCountdown();
        var text = l.Source.Length > 2500 ? l.Source[..2500] + "\n…" : l.Source;
        text += "\n\n" + L.F("（原文一共 {0} 字，出处：{1}）", l.SourceChars, l.Origin.Replace("\n", "、"));
        panel.ShowCard(text, L.T("任务原文"), new (string, bool, Action)[] { (L.T("回到清单"), true, () => ShowLongChecklist()) });
    }

    private void StartLongItems()
    {
        if (pauseGate.Held || longTask is not { } l || l.FirstOpen < 0) return;
        panel.StopCountdown();
        l.Started = true;
        l.Save();
        RunLongItem(l.FirstOpen);
    }

    /// 做一条：要上传的还没文件先等你放；回到这条说的页面（找到它，滚回看到的地方）；带着这条的原文、清单、记下的值，走原来那条路
    private async void RunLongItem(int k)
    {
        if (!Active || pauseGate.Held || longTask is not { } l || k < 0 || k >= l.Items.Count) return;
        preparingLongItem = k;
        l.Current = k;
        l.Started = true;
        l.Items[k].Stuck = false;
        l.Save();
        var it = l.Items[k];
        if (it.Upload.Length > 0 && files.Count == 0) { ShowLongUpload(k); return; }
        var ct = Restart();
        Unpause();
        int n = l.Items.Count;
        var text = L.F("第 {0}/{1} 条：{2}", k + 1, n, it.Action);
        Log.Write($"长任务：第 {k + 1}/{n} 条");
        buddy.State = CursorBuddy.Mood.Thinking;
        panel.RunTitle = L.F("第 {0}/{1} 条", k + 1, n);
        if (Mode == GuideMode.Goal)
        {
            SyncModeUi(true);
            panel.SetRun(true, Math.Max(1, totalSteps), RunMax());
            panel.RunQuietly(text);
        }
        else
        {
            panel.SetRun(AutoWanted, Math.Max(1, totalSteps), RunMax());
            panel.ShowBusy(text);
        }
        try
        {
            foreach (var f in files.ToList())
                if (f.Reading is { } reading) await reading;
            ct.ThrowIfCancellationRequested();
            var note = await LongGoTo(it.Page, ct);
            ct.ThrowIfCancellationRequested();
            if (!Active || longTask != l || l.Current != k) return;
            if (it.Page.Length > 0 && note == null) { preparingLongItem = null; ShowLongTargetMissing(k); return; }
            preparingLongItem = null;
            var block = files.Count == 0 && folders.Count == 0 ? "" : Attachments.ForAi(files, folders);
            goal = LongTask.ItemGoal(l, k, block, it.Upload.Length > 0 ? files.Select(f => f.Path).ToList() : null);
            history.Clear();
            if (note != null) history.Add(note);
            historyAtStep = history.Count;
            stepCount = scrollCount = stuckScrolls = goneRetries = 0;
            runSteps = 0;
            noChangeRun = 0;
            sameSteps = 0;
            lastStepSig = "";
            lastLookSig = "";
            lastLookHistory = -1;
            otherWays = 0;
            queued.Clear();
            asking = null;
            plan = null;
            confirmingPlan = awaitingPlan = false;
            finished = false;
            pausedTask = null;
            if (it.Page.Length > 0) LookAgain();
            else Later(0.3, () => { if (Active && longTask == l && l.Current == k && it.Open) LookAgain(); });
        }
        catch (OperationCanceledException) { }
        catch (Exception e)
        {
            if (!CurrentWork(ct) || longTask != l) return;
            preparingLongItem = null;
            ShowError(e);
        }
    }

    private void ShowLongTargetMissing(int k)
    {
        if (!Active || longTask is not { } l || l.Current != k) return;
        l.Items[k].Stuck = true;
        l.Save();
        goal = "";
        queued.Clear();
        panel.StopCountdown();
        current = null;
        ClearPoint();
        buddy.State = CursorBuddy.Mood.Idle;
        panel.SetRun(false, 0, 0);
        panel.Quiet = false;
        string message = L.F("第 {0}/{1} 条卡住了：", k + 1, l.Items.Count) + L.T("无法确认目标。请打开正确的页面或文件，然后再试一次。") + "\n" + l.Items[k].Page;
        panel.ShowCard(message, L.T("这一条卡住了"), new (string, bool, Action)[]
        {
            (L.T("再试一次"), true, () => { if (Active && longTask == l && l.Current == k) RunLongItem(k); }),
            (L.T("跳过这条"), false, () => { if (Active && longTask == l && l.Current == k) SkipLongItem(); }),
        });
        if (panel.Collapsed) panel.Expand(false);
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// 要上传的文件还没放进来：请你拖进来（或点 📎），再点「继续」（用原来的放入文件、上传的路）
    private void ShowLongUpload(int k)
    {
        if (longTask is not { } l) return;
        buddy.State = CursorBuddy.Mood.Idle;
        panel.SetRun(false, 0, 0);
        var text = L.F("第 {0}/{1} 条要上传：{2}。", k + 1, l.Items.Count, l.Items[k].Upload) + "\n" + L.T("把文件拖进来（或点 📎 选），再点「继续」。");
        panel.Quiet = false;
        panel.ShowCard(text, L.T("等你放文件"), new (string, bool, Action)[]
        {
            (L.T("继续"), true, () => { if (files.Count == 0) ShowLongUpload(k); else RunLongItem(k); }),
            (L.T("跳过这条"), false, SkipLongItem),
        });
        if (panel.Collapsed) panel.Expand(false);
        Log.Write($"长任务：第 {k + 1} 条要上传文件，等你放");
        Waiting?.Invoke(panel.CurrentMessage);
    }

    /// AI 说这一条做好了：打勾，记一句结果、带走的值、这一页看到哪；接着做下一条（都做完了：小结）
    private bool LongItemDone(string? text)
    {
        if (longTask is not { Started: true } l || l.Current < 0 || l.Current >= l.Items.Count || !l.Items[l.Current].Open) return false;
        int k = l.Current;
        var said = (text ?? "").Trim();
        int tick = said.IndexOf('✓');
        if (tick >= 0 && tick < 8) said = said[(tick + 1)..].Trim();
        if (said == "…") said = "";
        l.Items[k].Done = true;
        l.Items[k].Stuck = false;
        l.Items[k].Result = LongJson.Cut(said, 200);
        foreach (var (name, value) in LongTask.Values(said, l.Items[k].Gives)) l.SetValue(name, value);
        l.Save();
        current = null;
        ClearPoint();
        Log.Write($"长任务：第 {k + 1} 条做好了（{l.DoneCount}/{l.Items.Count}）");
        _ = AfterLongItem(l, k);
        return true;
    }

    private async Task AfterLongItem(LongTaskState l, int k)
    {
        if (pauseGate.Held) return;
        var ct = Restart();
        try
        {
            var lbl = await LongNote(taskWindow, ct: ct);
            if (!CurrentWork(ct) || longTask != l || l.Current != k) return;
            if (lbl != null && l.Items[k].Page.Length == 0) { l.Items[k].Page = lbl.Tag; l.Save(); }
        }
        catch (Exception e) { Log.Write($"长任务：记页面出错 {e.GetType().Name}"); }
        if (!CurrentWork(ct) || longTask != l || l.Current != k) return;
        int next = l.FirstOpen;
        if (next >= 0)
        {
            panel.ShowBusy(L.F("✓ 第 {0}/{1} 条做好了，接着做第 {2} 条…", k + 1, l.Items.Count, next + 1));
            Later(0.5, () => { if (Active && longTask == l && l.Current == k && l.FirstOpen == next) RunLongItem(next); });
        }
        else FinishLong();
    }

    /// 都做完了（打勾的、跳过的）：清单、结果、记下的值当成结果；本机存的长任务删掉
    private void FinishLong()
    {
        if (longTask is not { } l) return;
        int skipped = l.Items.Count(i => i.Skipped);
        var text = new StringBuilder(skipped > 0
            ? L.F("清单：记录完成 {0} 条，跳过 {1} 条。", l.DoneCount, skipped)
            : L.F("长任务做完了：{0} 条做好", l.DoneCount));
        for (int i = 0; i < l.Items.Count; i++)
        {
            var it = l.Items[i];
            text.Append($"\n{(it.Done ? "✓" : "–")} {i + 1}. {it.Action}").Append(it.Result.Length == 0 ? "" : " → " + it.Result);
        }
        if (l.Values.Count > 0) text.Append('\n').Append(L.T("记下的值：")).Append(string.Join("；", l.Values.Select(v => $"{v.Name} = {v.Value}")));
        goal = l.Goal + "\n(Long task: the guide did the checklist item by item: "
               + string.Join("; ", l.Items.Select((x, i) => $"{i + 1}. {x.Action} [{(x.Done ? "done" : "skipped")}]")) + ")";
        LongTaskState.Clear();
        longTask = null;
        panel.RunTitle = "";
        Log.Write($"长任务：清单已结束（跳过 {skipped} 条），清单和页面编号都删掉了");
        Finish(text.ToString(), outcome: skipped > 0 ? ReportOutcome.Partial : ReportOutcome.Checking);
    }

    /// 这一条卡住了：只停这一条。换个办法 / 再试一次 / 跳过这条
    private void LongStuck(string reason)
    {
        if (longTask is not { } l) return;
        l.Items[l.Current].Stuck = true;
        l.Save();
        pausedTask = null;
        resumeFromFile = false;
        buddy.State = CursorBuddy.Mood.Idle;
        panel.SetRun(false, 0, 0);
        panel.Quiet = false;
        var text = L.F("第 {0}/{1} 条卡住了：", l.Current + 1, l.Items.Count) + (reason.Length == 0 ? L.T("没在往前走。") : reason) + "\n\n" + LongTask.ChecklistText(l);
        panel.ShowCard(text, L.T("这一条卡住了"), new (string, bool, Action)[]
        {
            (L.T("换个办法"), true, OtherWay),
            (L.T("再试一次"), false, ContinueTask),
            (L.T("跳过这条"), false, SkipLongItem),
        });
        if (panel.Collapsed) panel.Expand(false);
        Log.Write($"长任务：第 {l.Current + 1} 条卡住了，别的条等着");
        Waiting?.Invoke(panel.CurrentMessage);
    }

    private void SkipLongItem()
    {
        if (longTask is not { } l || l.Current < 0 || l.Current >= l.Items.Count) return;
        pausedTask = null;
        l.Items[l.Current].Skipped = true;
        l.Items[l.Current].Stuck = false;
        l.Items[l.Current].Result = L.T("跳过了");
        l.Save();
        Log.Write($"长任务：第 {l.Current + 1} 条跳过了");
        int next = l.FirstOpen;
        if (next >= 0) RunLongItem(next); else FinishLong();
    }

    /// 向导打开时，上次的长任务还没做完：接着做 / 不要了
    private void ShowLongResume(LongTaskState l)
    {
        int k = Math.Max(0, l.FirstOpen) + 1;
        var text = L.F("上次的长任务还没做完：「{0}」", l.Goal) + "\n" + L.F("从第 {0}/{1} 条接着做（已做好 {2} 条）。", k, l.Items.Count, l.DoneCount)
                   + "\n\n" + LongTask.ChecklistText(l);
        panel.ShowCard(text, L.T("长任务 · 还没做完"), new (string, bool, Action)[]
        {
            (L.T("接着做"), true, () => ResumeLongPressed(l)),
            (L.T("不要了"), false, () =>
            {
                LongTaskState.Clear();
                Log.Write("长任务：上次存下的不要了，删掉了");
                panel.ShowMessage(L.T("好，上次的长任务不要了。"), GuidePanel.Kind.Info);
            }),
        });
        Log.Write($"上次的长任务还在：第 {k}/{l.Items.Count} 条");
        Waiting?.Invoke(panel.CurrentMessage);
    }

    private void ResumeLongPressed(LongTaskState l)
    {
        var m = Enum.IsDefined(typeof(GuideMode), l.Mode) ? (GuideMode)l.Mode : GuideMode.Goal;
        if (Mode != m) Mode = m;
        panel.SetMode(Mode);
        longResume = l;
        Ask(l.Goal);
    }

    /// 接着做：清单还没开始的摆清单，开始过的从第一条没做好的接着做
    private void ResumeLong(LongTaskState l)
    {
        longTask = l;
        Log.Write("长任务：照存下的清单接着做");
        if (l.Started && l.FirstOpen >= 0) RunLongItem(l.FirstOpen); else ShowLongChecklist();
    }

    /// 记下（或更新）任务窗口现在这一页的编号和看到哪。新的网址 / 文件 / 窗口给一个新编号（页面2、文件1…，最多 20 个）
    private async Task<LongLabel?> LongNote(IntPtr w, string? knownUrl = null, bool spot = true, CancellationToken ct = default)
    {
        if (!Active || ct.IsCancellationRequested || longTask is not { } l || w == IntPtr.Zero) return null;
        int k = l.Current;
        bool Valid() => Active && !ct.IsCancellationRequested && longTask == l && l.Current == k;
        var env = LongEnv.Real;
        string url, title, path;
        try
        {
            url = await env.Url(w);
            title = env.Title(w);
            path = env.Path(w);
        }
        catch (Exception e) { Log.Write($"长任务：读不到这一页是哪 {e.GetType().Name}"); return null; }
        if (url.Length == 0) url = knownUrl ?? "";
        if (!Valid()) return null;
        LongLabel? lbl = null;
        if (url.Length > 0) lbl = l.Labels.FirstOrDefault(x => x.Kind == "page" && LongPages.SameUrl(x.Url, url));
        if (lbl == null)
            foreach (var x in l.Labels.Where(x => x.Kind == "file"))
                if (await LongPages.MatchesAsync(x, w, env)) { lbl = x; break; }
        if (!Valid()) return null;
        if (lbl == null && url.Length == 0 && path.Length == 0)
            lbl = l.Labels.FirstOrDefault(x => x.Kind == "window" && x.Window == (long)w && x.Title == title && x.Pid == env.Pid(w));
        if (lbl == null)
        {
            if (l.Labels.Count >= 20) return null;
            var kind = url.Length > 0 ? "page" : path.Length > 0 ? "file" : "window";
            lbl = new LongLabel { Kind = kind, N = l.Labels.Count(x => x.Kind == kind) + 1, Url = url, Path = path, Name = LongJson.Cut(title, 40) };
            l.Labels.Add(lbl);
            Log.Write($"长任务：记下一个新的（{lbl.Tag}）");
        }
        lbl.Window = (long)w;
        lbl.Pid = env.Pid(w);
        if (title.Length > 0) lbl.Title = title;
        if (spot && w == taskWindow)
        {
            double fraction = -1;
            try { fraction = await env.Fraction(w); } catch { }
            if (!Valid() || w != taskWindow) return null;
            int top = FakeWindowsForTest ? 0 : Native.VisibleBounds(w).Top;
            LongPages.Spot(lbl, lastItems.Where(i => i.Window == w || i.Window == IntPtr.Zero).ToList(), top, url, fraction);
        }
        l.Save();
        return lbl;
    }

    /// 开一个网页（回到关掉了的页面）：有扩展就在任务窗口里开标签页，没有就在向导自己的浏览器窗口里开（都不抢前台）
    private async Task<bool> LongOpenPage(string url, CancellationToken ct)
    {
        RequireCurrentWork(ct);
        if (OpenPageForTest is { } fake)
        {
            var w = fake(url);
            if (w == IntPtr.Zero) return false;
            SwitchTask(w);
            return true;
        }
        if (Web.Trial && await Web.TabForWindowAsync(taskWindow) is long near)
        {
            ct.ThrowIfCancellationRequested();
            return await Web.OpenTabAsync(url, near);
        }
        ct.ThrowIfCancellationRequested();
        return await OpenOwnWindowAsync(url, taskWindow, ct);
    }

    /// 回到这一条说的页面（页面2 / 文件1）：先记下现在这一页看到哪；按网址、标题、路径在开着的标签、窗口里找（你挪过、关过都算），
    /// 找到了换过去（不抢你正在用的窗口），滚回上次看到的那行字；关掉了就重新打开。返回给 AI 的一句（null：没换）
    private async Task<string?> LongGoTo(string tag, CancellationToken ct)
    {
        if (!Active || longTask is not { } l || tag.Length == 0 || l.Label(tag) is not { } stored) return null;
        var lbl = stored.Snapshot(); // Snapshot the old spot before noting the current window.
        int k = l.Current;
        bool Valid() => !ct.IsCancellationRequested && Active && longTask == l && l.Current == k;
        await LongNote(taskWindow, ct: ct);
        if (!Valid()) return null;
        var env = LongEnv.Real;
        LongMove mv;
        try { mv = await LongPages.MoveAsync(lbl, taskWindow, env, ct); }
        catch (OperationCanceledException) { throw; }
        catch (Exception e) { Log.Write($"长任务：找页面出错 {e.GetType().Name}"); return null; }
        if (!Valid()) return null;
        OnLongMoveForTest?.Invoke(mv, lbl.Tag);
        if (!Valid()) return null;
        string how;
        IntPtr hint;
        bool search = false;
        switch (mv.Kind)
        {
            case "stay": hint = taskWindow; how = "already on the verified target"; break;
            case "window": hint = mv.Window; how = "found the verified window"; break;
            case "tab": hint = mv.Window; how = "switched to its verified tab"; break;
            case "reopen" when lbl.Kind == "page":
                if (!await LongOpenPage(mv.What, ct) || !Valid()) return null;
                hint = taskWindow; search = true; how = "reopened and verified the page"; break;
            case "reopen":
                if (!Log.IsTestCopy)
                {
                    try { Process.Start(new ProcessStartInfo(mv.What) { UseShellExecute = true }); }
                    catch (Exception e) { Log.Write($"长任务：文件打不开 {e.GetType().Name}"); return null; }
                }
                hint = taskWindow; search = true; how = "reopened and verified the file"; break;
            default: return null;
        }
        IntPtr w = IntPtr.Zero;
        for (int i = 0; i < (mv.Kind == "stay" ? 1 : 8) && w == IntPtr.Zero; i++)
        {
            if (!Valid()) return null;
            if (i > 0) await Task.Delay(FakeWindowsForTest ? 10 : 200, ct);
            var candidates = search ? new[] { hint }.Concat(env.Windows()).Distinct() : new[] { hint };
            foreach (var candidate in candidates)
            {
                if (!Valid()) return null;
                if (candidate != IntPtr.Zero && await LongPages.MatchesAsync(lbl, candidate, env)) { w = candidate; break; }
            }
        }
        if (!Valid() || w == IntPtr.Zero) return null;
        if (mv.Raise) env.Raise(w);
        if (taskWindow != w) SwitchTask(w);
        async Task<bool> OnTarget() => Valid() && taskWindow == w && await LongPages.MatchesAsync(lbl, w, env) && Valid() && taskWindow == w;
        if (!await OnTarget()) return null;
        var spot = "";
        try
        {
            if (!Valid()) return null;
            if (lbl.Anchor.Length > 0 && await env.Reveal(w, lbl.Anchor)) spot = $"scrolled back to \"{LongJson.Cut(lbl.Anchor, 60)}\"";
            else if (lbl.Fraction >= 0 && await OnTarget() && await env.ScrollTo(w, lbl.Fraction)) spot = "scrolled back to where it was";
        }
        catch (Exception e) { Log.Write($"长任务：滚不回去 {e.GetType().Name}"); }
        if (!await OnTarget()) return null;
        if (lbl.ListPage > 0) spot += (spot.Length == 0 ? "" : "; ") + $"it was on list page {lbl.ListPage}: go back to that page if the list shows another";
        if (lbl.Expanded.Count > 0) spot += (spot.Length == 0 ? "" : "; ") + "these parts were open: " + string.Join(", ", lbl.Expanded);
        Log.Write($"长任务：已核实 {lbl.Tag}");
        return $"The guide went back to {lbl.ForAi}: {how}" + (spot.Length == 0 ? "." : $"; {spot}.");
    }
}
