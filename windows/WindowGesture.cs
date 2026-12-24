namespace TypeflyGuide;

internal readonly record struct WindowStamp(IntPtr Window,uint Pid,string Title,Rectangle Bounds)
{
    internal static WindowStamp Take(IntPtr h)=>new(h,Native.ProcessOf(h),Native.WindowText(h),Native.VisibleBounds(h));
    internal bool Valid(IntPtr h)=>h!=0 && Window==h && Native.IsWindow(h) && !Native.IsIconic(h) && Native.IsWindowVisible(h) && Pid!=0 && this==Take(h);
}

internal sealed partial class Guide
{
    private WindowStamp observation;
    private WindowStamp queueStamp;
    private bool quickQuery,localFont;
    private readonly HashSet<string> corrections=new(StringComparer.OrdinalIgnoreCase);

    private void OfferDrag(GuideStep step,Rectangle from,Rectangle to,int number){
        if(FakeActionsForTest || Log.IsTestCopy || OnlyWindow!=0 || plan is { Background:true } && taskWindow!=ownWindow ||
            Refusal(false)!=null || !observation.Valid(taskWindow) || !observation.Bounds.Contains(Mid(from)) || !observation.Bounds.Contains(Mid(to)) ||
            GuideStep.IsRisky(step.ToText??"") || GuideStep.IsRisky(step.TargetText??"") || GuideStep.IsRisky(step.Say) ||
            GuideStep.IsSecret(step.TargetText??"") || GuideStep.IsSecret(step.ToText??"")) {
            ShowManual(step,number);return;
        }
        var a=Mid(from);var b=Mid(to);
        bool model=Mode==GuideMode.Goal && TaskPolicy.Model(goalShown) && Web.IsRealBrowser(taskWindow) && plan is not { Background:true } &&
            observation.Title.EndsWith(" - Tinkercad - Google Chrome",StringComparison.OrdinalIgnoreCase) &&
            Web.RenderArea(taskWindow).Contains(a) && Web.RenderArea(taskWindow).Contains(b) && a.Y>observation.Bounds.Top+150 && b.Y>observation.Bounds.Top+150 && noChangeRun==0 && AutoAnswer!=false;
        if(model) {DragWindow(step,from,to);return;}
        current=step;
        panel.ShowConfirm(number,DeskText.T("仅在当前窗口拖动一次？","Drag once in this window?")+"\n"+observation.Title+"\n"+step.Say+$"\n({a.X}, {a.Y}) → ({b.X}, {b.Y})");
        Waiting?.Invoke(panel.CurrentMessage);
    }

    private async void DragWindow(GuideStep step,Rectangle from,Rectangle to){
        var ct=Restart();
        var stamp=observation;
        var h=stamp.Window;var a=Mid(from);var b=Mid(to);
        IntPtr child=0,lp=0;
        bool down=false;
        bool Valid()=>CurrentWork(ct) && !paused && stamp.Valid(taskWindow) && Native.RootOf(child)==h &&
            Native.GetAsyncKeyState(1)>=0 && Native.GetAsyncKeyState(2)>=0;
        bool Location(Point p){
            var pt=new Native.POINT{X=p.X,Y=p.Y};
            if(!Native.ScreenToClient(child,ref pt) || pt.X<0 || pt.Y<0 || pt.X>32767 || pt.Y>32767) return false;
            lp=(IntPtr)((pt.Y<<16)|pt.X);return true;
        }
        try {
            current=null;ClearPoint();ClearQueuedSteps();
            panel.ShowBusy(DeskText.T("正在拖动并核对位置…","Dragging and checking the result…"));
            await Task.Delay(100,ct);
            RequireCurrentWork(ct);
            child=Native.DeepChildAt(h,a);
            if(child==0 || child!=Native.DeepChildAt(h,b) || !Valid() || Refusal(false)!=null ||
                Native.ProcessOf(child)!=stamp.Pid || Math.Abs(Native.GetDpiForWindow(child)-Native.ScaleAt(a)*96)>2 ||
                !Location(a) || !Native.PostMessage(child,Native.WM_MOUSEMOVE,0,lp)){
                PointAgain(step,from,DeskText.T("窗口或拖动区域已变化，请重新定位。","Window or drag target changed."));return;
            }
            await Task.Delay(45,ct);
            if(!Valid() || !Native.PostMessage(child,Native.WM_LBUTTONDOWN,(IntPtr)Native.MK_LBUTTON,lp)) {
                if(CurrentWork(ct)) PointAgain(step,from,DeskText.T("未能开始拖动。","Could not start drag."));return;
            }
            down=true;
            bool sent=true;
            try {
                for(int i=1;i<=22;i++){
                    await Task.Delay(14,ct);
                    var p=new Point(a.X+(b.X-a.X)*i/22,a.Y+(b.Y-a.Y)*i/22);
                    if(!Valid() || Native.DeepChildAt(h,p)!=child || !Location(p) ||
                        !Native.PostMessage(child,Native.WM_MOUSEMOVE,(IntPtr)Native.MK_LBUTTON,lp)){sent=false;break;}
                }
            } finally {
                if(down && Native.IsWindow(child) && Native.ProcessOf(child)==stamp.Pid)
                    sent=Native.PostMessage(child,Native.WM_LBUTTONUP,0,lp) && sent;
            }
            RequireCurrentWork(ct);
            if(!sent || !stamp.Valid(taskWindow)){PointAgain(step,from,DeskText.T("拖动中断，请核对位置。","Drag interrupted. Check the target."));return;}
            lastActionTicks=Environment.TickCount64;
            history.Add(step.Say+" (window drag dispatched, NOT verified. Inspect the new position before continuing; never blindly repeat.)");
            doneSays.Add(step.Say);
            await Task.Delay(360,ct);RequireCurrentWork(ct);LookAgain();
        } catch(OperationCanceledException){} catch(Exception e){if(CurrentWork(ct)) Failed(e);}
    }
}
