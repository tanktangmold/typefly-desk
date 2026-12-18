namespace TypeflyGuide;

/// 设置里「说话提问」那一块（给做设置窗口的人用）：DeskVoice.BuildSettings(host) 往 host 里放一个竖着排的小面板：
/// 一行状态（语音模型下好了没有、识别库在哪）、一个按钮（下载语音模型 / 取消下载 / 重新检查）、一行灰字说明。
/// 模型和 Typefly 输入法是同一个文件（%LOCALAPPDATA%\Typefly\models\ggml-small.bin），下好一次两边都能用；只在本机转文字，不上传。
/// 下载进度自己跟着 Asr.Changed 更新；host 关掉时自动退订
internal static class DeskVoice
{
    public static Control BuildSettings(Control host)
    {
        var box = new FlowLayoutPanel
        {
            FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            BackColor = Color.Transparent, Margin = new Padding(0), Padding = new Padding(0),
        };
        var status = new Label { AutoSize = true, Margin = new Padding(0, 0, 0, 6) };
        var button = new Button { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, Margin = new Padding(0, 0, 0, 6), FlatStyle = FlatStyle.System };
        var note = new Label
        {
            AutoSize = true, MaximumSize = new Size(Math.Max(240, host.ClientSize.Width - 24), 0), ForeColor = SystemColors.GrayText,
            Text = L.T("说话提问在这台电脑上转成文字，不上传；中文、英文、日文等自动认出。双击 Ctrl、第二下按住不放说，松开就问。") + "\n" +
                   L.F("语音模型和 Typefly 输入法共用一个文件（约 {0} MB），下好一次两边都能用。", Asr.SizeMB),
        };
        void Refresh()
        {
            if (box.IsDisposed) return;
            if (Asr.Downloading)
            {
                status.Text = L.F("正在下载语音模型…{0}%", (int)(Math.Max(0, Asr.Progress) * 100));
                button.Text = L.T("取消下载");
            }
            else if (Voice.Ready)
            {
                status.Text = L.T("语音模型：已就绪 ✓");
                button.Text = L.T("重新检查");
            }
            else if (!Asr.LibraryReady)
            {
                status.Text = L.T("找不到语音识别的文件（typefly_asr.dll）：重新安装 Typefly Desk。");
                button.Text = L.T("重新检查");
            }
            else
            {
                status.Text = Asr.LastError ?? L.T("语音模型：还没下载（说话提问要用）");
                button.Text = L.F("下载语音模型（约 {0} MB）", Asr.SizeMB);
            }
        }
        button.Click += (_, _) =>
        {
            if (Asr.Downloading) Asr.CancelDownload();
            else if (!Voice.Ready && Asr.LibraryReady) _ = Asr.DownloadAsync();
            Refresh();
        };
        Action changed = () => { try { if (box.IsHandleCreated) box.BeginInvoke(Refresh); } catch { } };
        Asr.Changed += changed;
        box.Disposed += (_, _) => Asr.Changed -= changed;
        box.Controls.AddRange(new Control[] { status, button, note });
        Refresh();
        host.Controls.Add(box);
        return box;
    }
}
