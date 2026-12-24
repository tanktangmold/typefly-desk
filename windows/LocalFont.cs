using Interop.UIAutomationClient;
namespace TypeflyGuide;

internal static partial class Uia
{
    internal static Task<string?> SelectedFont(IntPtr h) => Run<string?>(a => {
        if(h==0 || Native.GetForegroundWindow()!=h) return null;
        var root=a.ElementFromHandle(h);
        var focused=a.GetFocusedElement();
        if(root==null || focused==null || focused.CurrentIsPassword!=0 || focused.CurrentProcessId!=root.CurrentProcessId) return null;
        var chain=new List<IUIAutomationElement>();
        for(var e=focused;e!=null && chain.Count<20;e=a.ControlViewWalker.GetParentElement(e)){
            chain.Add(e);
            if(a.CompareElements(e,root)!=0) break;
        }
        if(a.CompareElements(chain[^1],root)==0) return null;
        foreach(var e in chain){
            if(e.CurrentIsPassword!=0) return null;
            if(e.GetCurrentPattern(10014) is not IUIAutomationTextPattern text) continue;
            var selection=text.GetSelection();
            if(selection==null || selection.Length==0) continue;
            var faces=new HashSet<string>();
            for(int i=0;i<selection.Length && i<16;i++){
                var range=selection.GetElement(i);
                if(string.IsNullOrEmpty(range.GetText(1))) continue;
                if(range.GetAttributeValue(40005) is not string family || string.IsNullOrWhiteSpace(family) ||
                   range.GetAttributeValue(40006) is not double size || !double.IsFinite(size) || size<=0) return null;
                faces.Add($"{family} · {size:0.##} pt");
            }
            if(selection.Length>16) return null;
            if(faces.Count>0) return string.Join(" / ",faces);
        }
        // Office may expose only the Home ribbon, not the selected text.
        var filter=a.CreateAndCondition(a.CreatePropertyCondition(30022,false),
            a.CreateOrCondition(a.CreatePropertyCondition(30003,ComboBox),a.CreatePropertyCondition(30003,Edit)));
        var controls=root.FindAll(TreeScope.TreeScope_Descendants,filter);
        var names=new HashSet<string>(); var sizes=new HashSet<double>();
        if(controls.Length>200)return null;
        for(int i=0;i<controls.Length;i++){
            var field=controls.GetElement(i);
            if(field.CurrentIsPassword!=0 || field.CurrentIsEnabled==0)continue;
            string key=(field.CurrentName??"").Trim().TrimEnd(':','：').ToLowerInvariant();
            bool family=key is "字体" or "字型" or "font" or "font name" or "フォント";
            bool size=key is "字号" or "字號" or "字体大小" or "font size" or "フォント サイズ";
            if(!family && !size)continue;
            var parent=a.ControlViewWalker.GetParentElement(field);
            int depth=0;
            while(parent!=null && parent.CurrentControlType!=ToolBar && parent.CurrentControlType!=Document &&
                a.CompareElements(parent,root)==0 && ++depth<10)parent=a.ControlViewWalker.GetParentElement(parent);
            if(parent==null || parent.CurrentControlType!=ToolBar || field.GetCurrentPattern(10002) is not IUIAutomationValuePattern v)continue;
            var value=v.CurrentValue.Trim();
            if(family && value.Length is >0 and <100)names.Add(value);
            if(size && double.TryParse(value.Replace("pt","",StringComparison.OrdinalIgnoreCase),out double pt) && double.IsFinite(pt) && pt>0)sizes.Add(pt);
        }
        return names.Count==1 && sizes.Count==1 ? DeskText.T("工具栏显示 ","Toolbar: ")+names.Single()+" · "+sizes.Single()+" pt" : null;
    });
}

internal sealed partial class Guide
{
    private static bool FontApp(IntPtr h) {
        try {
            using var p=System.Diagnostics.Process.GetProcessById((int)Native.ProcessOf(h));
            return p.ProcessName.ToLowerInvariant() is "powerpnt" or "winword" or "excel" or "wordpad" or "onenote";
        } catch {return false;}
    }
    private async void QueryFont() {
        var ct=Restart();
        var h=taskWindow; var title=Native.WindowText(h); var pid=Native.ProcessOf(h);
        string? found=null;
        panel.ShowBusy(DeskText.T("正在读取字体和字号…","Reading font and size…"));
        try {
            for(int i=0;i<2;i++){
                RequireCurrentWork(ct);
                if(taskWindow!=h || Native.ProcessOf(h)!=pid || Native.WindowText(h)!=title) break;
                found=await Uia.SelectedFont(h).WaitAsync(TimeSpan.FromSeconds(2),ct);
                if(found!=null) break;
                if(i==0) await Task.Delay(180,ct);
            }
        } catch(OperationCanceledException){return;} catch(Exception x){Log.Write("font: "+x.GetType().Name);}
        if(!CurrentWork(ct) || paused) return;
        if(taskWindow!=h || Native.GetForegroundWindow()!=h || Native.ProcessOf(h)!=pid || Native.WindowText(h)!=title) found=null;
        Finish(found ?? DeskText.T("请选中同一格式的文字再查。当前窗口没有提供确切的字体和字号。","Select text with a single format. This window did not expose a definite font and size."),outcome:found==null?ReportOutcome.Partial:ReportOutcome.Answer,allowReview:false);
    }
}
internal static class DeskText {
    internal static string T(string zh,string en)=>L.Language.StartsWith("zh")?zh:en;
}
