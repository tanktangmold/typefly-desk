using Interop.UIAutomationClient;
using System.Runtime.InteropServices;
namespace TypeflyGuide;
internal static partial class Uia
{
    // Read only the focused non-password text control. Never read the clipboard.
    internal static Task<(int[] Id,string Selection)?> Selection(IntPtr h) => Run<(int[],string)?>(a=>{
        var e=a.GetFocusedElement();
        if(e==null || e.CurrentIsPassword!=0 || e.CurrentIsEnabled==0 || e.CurrentControlType is not (Edit or Document) ||
            e.CurrentProcessId!=Native.ProcessOf(h) || e.GetCurrentPattern(10014) is not IUIAutomationTextPattern p) return null;
        var ranges=p.GetSelection();
        if(ranges==null || ranges.Length!=1) return null;
        var selected=ranges.GetElement(0).GetText(4097);
        if(selected.Length>4096)return null;
        return (e.GetRuntimeId(),selected);
    });
}
internal sealed partial class Guide
{
    [DllImport("user32.dll")] private static extern uint GetClipboardSequenceNumber();
    private async void DirectAction(Literal op){
        var ct=Restart();var stamp=WindowStamp.Take(taskWindow);var h=taskWindow;
        bool Valid()=>CurrentWork(ct) && !paused && stamp.Valid(taskWindow) && Native.GetForegroundWindow()==h && Refusal(false)==null && !Native.IsShellWindow(h);
        void Miss(){if(CurrentWork(ct))Finish(DeskText.T("目标不明确或窗口发生变化，未继续操作。","Target unclear or window changed. Stopped."),outcome:ReportOutcome.Partial);}
        try {
            RequireCurrentWork(ct);
            if(op.Kind=="math"){Finish(op.Value,outcome:ReportOutcome.Answer);return;}
            if(op.Kind=="settings"){
                using var p=System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(op.Value){UseShellExecute=true});
                Finish(DeskText.T("已请求打开 Windows 设置。","Requested Windows Settings."),outcome:ReportOutcome.Answer);return;
            }
            if(!Valid()){Miss();return;}
            if(op.Kind=="toolbar"){
                using var process=System.Diagnostics.Process.GetProcessById((int)stamp.Pid);
                if(process.ProcessName.ToLowerInvariant() is not ("powerpnt" or "winword" or "mspaint" or "photos" or "microsoft.photos")){Miss();return;}
            }
            var clip=GetClipboardSequenceNumber();
            var before=op.Kind=="edit"?await Uia.Selection(h).WaitAsync(TimeSpan.FromSeconds(2),ct):null;
            if(op.Kind=="edit" && (before==null || (op.Value is "C" or "X") && before.Value.Selection.Length==0)){Miss();return;}
            async Task<Item?> Exact(string label){
                if(GuideStep.IsRisky(label)||GuideStep.IsSecret(label))return null;
                var items=await Uia.ReadAsync(stamp.Bounds,h,h,Native.ScaleAt(Mid(stamp.Bounds))).WaitAsync(TimeSpan.FromSeconds(3),ct);
                bool Match(Item i){
                    if(op.Kind!="toolbar")return i.Name==label;
                    if(i.Kind!="button")return false;
                    var text=i.Name.Trim().ToLowerInvariant();
                    return label=="crop" ? text is "裁剪" or "裁切" or "crop" or "トリミング" : text is "分享" or "共享" or "share" or "共有";
                }
                var hits=items.Where(i=>i.Window==h && i.Element!=null && Match(i) && i.IsControl && stamp.Bounds.Contains(i.Box)).Take(2).ToArray();
                return hits.Length==1?hits[0]:null;
            }
            Item? item=null;
            if(op.Kind is not ("wheel" or "edit")){
                item=await Exact(op.Value);
                if(item==null || !Valid()){Miss();return;}
                if(op.Kind=="拖动"){
                    var to=await Exact(op.Destination);
                    if(to==null || !Valid()){Miss();return;}
                    observation=stamp;
                    OfferDrag(new GuideStep{Kind=StepKind.Drag,Target=item.Box,TargetText=item.Name,To=to.Box,ToText=to.Name,Say=goalShown},item.Box,to.Box,1);return;
                }
            }
            if(!Valid()){Miss();return;}
            if(MessageBox.Show(goalShown+"\n"+stamp.Title,"Typefly Desk",MessageBoxButtons.OKCancel,MessageBoxIcon.Question,MessageBoxDefaultButton.Button2)!=DialogResult.OK){
                if(CurrentWork(ct)) Finish(DeskText.T("已取消","Cancelled"),outcome:ReportOutcome.Stopped);return;
            }
            RequireCurrentWork(ct);
            GiveBackFocus();await Task.Delay(150,ct);
            if(!Valid()){Miss();return;}
            if(op.Kind=="edit"){
                var now=await Uia.Selection(h).WaitAsync(TimeSpan.FromSeconds(2),ct);
                if(!Valid() || now==null || before==null || !before.Value.Id.SequenceEqual(now.Value.Id) || now.Value.Selection!=before.Value.Selection ||
                    op.Value=="V" && clip!=GetClipboardSequenceNumber()){Miss();return;}
                AutoClick.Press(new KeyPress("Ctrl+"+op.Value,op.Value[0],true,false,false,null,false));
            } else if(op.Kind=="wheel") await AutoClick.PostWheelAsync(h,Mid(stamp.Bounds),op.Value,ct);
            else if(item!=null){
                var found=await Exact(op.Value);
                if(!Valid() || found==null || found.Name!=item.Name || found.Kind!=item.Kind || !TaskPolicy.Near(item.Box,found.Box)){Miss();return;}
                var point=Mid(found.Box);
                if(Native.RootAt(point)!=h){Miss();return;}
                if(op.Kind is "右键" or "右键点击" or "双击" or "双击打开"){
                    var target=Native.DeepChildAt(h,point);
                    var pt=new Native.POINT{X=point.X,Y=point.Y};
                    if(target==0 || Native.RootOf(target)!=h || !Native.ScreenToClient(target,ref pt)){Miss();return;}
                    var lp=(IntPtr)((pt.Y<<16)|(pt.X&65535));
                    bool right=op.Kind.StartsWith("右");
                    if(!right && (!await AutoClick.PostClickAsync(h,point,ct)|| !Valid() || Native.DeepChildAt(h,point)!=target)){Miss();return;}
                    if(!Native.PostMessage(target,right?0x204:0x203,right?2:1,lp) || !Native.PostMessage(target,right?0x205:0x202,0,lp)){Miss();return;}
                }else if(!await AutoClick.PostClickAsync(h,point,ct)){Miss();return;}
            }
            if(CurrentWork(ct))Finish(DeskText.T("已发送操作，未核实界面结果。","Action sent. Result not verified."),outcome:ReportOutcome.Answer);
        } catch(OperationCanceledException){} catch(Exception){Miss();}
    }
}
