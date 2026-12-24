namespace TypeflyGuide;

internal sealed class LiveReader : Form
{
    private readonly TextBox display=new(){Multiline=true,ReadOnly=true,Dock=DockStyle.Fill,ScrollBars=ScrollBars.Vertical};
    private readonly System.Windows.Forms.Timer tick=new(){Interval=1500};
    private readonly WindowStamp target;
    private readonly long expires=Environment.TickCount64+300000;
    private LiveReader(WindowStamp stamp){
        target=stamp;
        Text=DeskText.T("本机实时读屏 · ","Local window text · ")+stamp.Title;
        Width=520;Height=420;
        Controls.Add(display);
        tick.Tick+=(_,_)=>ReadFrame();
        Shown+=(_,_)=>ReadFrame();
        FormClosed+=(_,_)=>tick.Dispose();
    }
    private bool Allowed()=>!IsDisposed && target.Valid(target.Window) && Environment.TickCount64<expires;
    private async void ReadFrame(){
        tick.Stop();
        if(!Allowed()){Close();return;}
        try{
            var text=await Task.Run(async ()=>{
                using var bitmap=ScreenShot.Grab(target.Bounds,target.Window);
                using var shot=new Shot(bitmap,target.Bounds,1,false);
                var lines=await TextFinder.FindAsync(shot,target.Bounds);
                return string.Join(Environment.NewLine,lines.Select(l=>l.Text));
            });
            if(!Allowed()){if(!IsDisposed)Close();return;}
            if(text.Length==0)text=DeskText.T("没有识别到文字。","No text detected.");
            if(display.Text!=text)display.Text=text;
            tick.Start();
        }catch(Exception){if(!IsDisposed)Close();}
    }
    internal static void Begin(){
        var h=Guide.Shared.MovieTarget();
        var s=WindowStamp.Take(h);
        if(!s.Valid(h) || Native.IsShellWindow(h) || s.Pid==Environment.ProcessId || Native.IsElevated(s.Pid) ||
            s.Bounds.Width is <32 or >8192 || s.Bounds.Height is <32 or >8192 || s.Title.Length==0){
            MessageBox.Show(DeskText.T("请先打开普通应用窗口。","Open a non-elevated application window first."));return;
        }
        if(MessageBox.Show(DeskText.T("仅识别此窗口的可见文字，最多 5 分钟。关闭读屏窗口即可停止。不保存、不发送给 AI。","Read only this window locally for up to 5 minutes. Close to stop. No saving or sending to AI.")+"\n"+s.Title,
            "Typefly Desk",MessageBoxButtons.OKCancel,MessageBoxIcon.Question,MessageBoxDefaultButton.Button2)==DialogResult.OK && s.Valid(h))
            new LiveReader(s).Show();
    }
}
