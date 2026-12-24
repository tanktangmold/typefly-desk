using System.Diagnostics;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Media.Core;
using Windows.Media.MediaProperties;
using Windows.Media.Transcoding;
using Windows.Storage;
using Windows.Storage.Streams;
namespace TypeflyGuide;

internal sealed class WindowMovie
{
    private readonly IntPtr window;
    private readonly uint pid;
    private readonly Rectangle area;
    private readonly int width,height;
    private volatile bool stop;
    private Exception? failure;
    private int count;
    private readonly Stopwatch clock=new();
    private const int Fps=12;
    internal WindowMovie(IntPtr h) {
        window=h; pid=Native.ProcessOf(h); area=Native.VisibleBounds(h);
        if(pid==0 || pid==Environment.ProcessId || area.Width<32 || area.Height<32 || area.Width>8192 || area.Height>8192 ||
            Native.IsShellWindow(h) || Native.IsIconic(h) || Native.IsElevated(pid))
            throw new InvalidOperationException(DeskText.T("请先打开普通应用窗口。","Open a non-elevated application window first."));
        var scale=Math.Min(1,Math.Min(1920d/area.Width,1080d/area.Height));
        width=(int)(area.Width*scale)&~1; height=(int)(area.Height*scale)&~1;
    }
    internal void Stop()=>stop=true;
    private void Sample(MediaStreamSource source,MediaStreamSourceSampleRequestedEventArgs args) {
        var r=args.Request;
        try {
            if(stop || !Native.IsWindow(window) || Native.ProcessOf(window)!=pid || Native.IsIconic(window)){r.Sample=null;return;}
            var bounds=Native.VisibleBounds(window);
            if(bounds.Size!=area.Size){r.Sample=null;return;}
            var delay=(int)(count*1000L/Fps-clock.ElapsedMilliseconds);
            if(delay>0) Thread.Sleep(Math.Min(delay,100));
            if(stop){r.Sample=null;return;}
            // Only PrintWindow. Never fall back to screen capture if the target is covered.
            using var original=ScreenShot.Grab(bounds,window);
            if(stop || Native.ProcessOf(window)!=pid){r.Sample=null;return;}
            using var frame=new Bitmap(width,height,PixelFormat.Format32bppRgb);
            using(var g=Graphics.FromImage(frame)) g.DrawImage(original,0,0,width,height);
            var bits=frame.LockBits(new Rectangle(0,0,width,height),ImageLockMode.ReadOnly,PixelFormat.Format32bppRgb);
            var data=new byte[width*height*4];
            try {Marshal.Copy(bits.Scan0,data,0,data.Length);} finally {frame.UnlockBits(bits);}
            if(count==0) {
                bool visible=false;
                for(int i=0;i<data.Length;i+=64) if(data[i]+data[i+1]+data[i+2]>25){visible=true;break;}
                if(!visible) throw new InvalidOperationException(DeskText.T("窗口没有可用画面。","Window capture is blank."));
                clock.Restart();
            }
            var sample=MediaStreamSample.CreateFromBuffer(data.AsBuffer(),clock.Elapsed);
            sample.Duration=TimeSpan.FromSeconds(1d/Fps);
            count=Math.Max(count+1,(int)(clock.Elapsed.TotalSeconds*Fps)+1);
            r.Sample=sample;
        } catch(Exception e){failure=e;r.Sample=null;}
    }
    internal async Task<string> Save(){
        var folder=Environment.GetFolderPath(Environment.SpecialFolder.MyVideos);
        if(string.IsNullOrEmpty(folder)) throw new DirectoryNotFoundException();
        var dir=Directory.CreateDirectory(Path.Combine(folder,"Typefly Desk"));
        var dest=await StorageFolder.GetFolderFromPathAsync(dir.FullName);
        var file=await dest.CreateFileAsync($"Typefly {DateTime.Now:yyyy-MM-dd HH.mm.ss}.partial",CreationCollisionOption.GenerateUniqueName);
        var props=VideoEncodingProperties.CreateUncompressed(MediaEncodingSubtypes.Bgra8,(uint)width,(uint)height);
        props.FrameRate.Numerator=Fps; props.FrameRate.Denominator=1;
        var stream=new MediaStreamSource(new VideoStreamDescriptor(props)){BufferTime=TimeSpan.Zero,CanSeek=false};
        stream.Starting+=(_,e)=>e.Request.SetActualStartPosition(TimeSpan.Zero);
        stream.SampleRequested+=Sample;
        var profile=MediaEncodingProfile.CreateMp4(VideoEncodingQuality.HD720p);
        profile.Audio=null;profile.Video.Width=(uint)width;profile.Video.Height=(uint)height;
        profile.Video.FrameRate.Numerator=Fps;profile.Video.FrameRate.Denominator=1;
        try {
            using(var output=await file.OpenAsync(FileAccessMode.ReadWrite)){
                var prep=await new MediaTranscoder().PrepareMediaStreamSourceTranscodeAsync(stream,output,profile);
                if(!prep.CanTranscode) throw new InvalidOperationException(prep.FailureReason.ToString());
                await prep.TranscodeAsync();
                await output.FlushAsync();
                if(count==0 || output.Size<512) throw failure ?? new InvalidOperationException(DeskText.T("没有录到画面。","No frames captured."));
            }
            await file.RenameAsync(Path.ChangeExtension(file.Name,"mp4"),NameCollisionOption.GenerateUniqueName);
            if(failure!=null) return DeskText.T("提前停止，已保存部分视频：","Stopped early. Partial video: ")+file.Path;
            return file.Path;
        } finally {stream.SampleRequested-=Sample;}
    }
}

internal sealed partial class Guide
{
    internal IntPtr MovieTarget()=>Active && taskWindow!=0 ? taskWindow : Native.TopAppWindow((uint)Environment.ProcessId);
}

internal static class DeskWindow
{
    internal static void Browser(){
        try {
            var paths=from root in new[]{Environment.SpecialFolder.ProgramFilesX86,Environment.SpecialFolder.ProgramFiles,Environment.SpecialFolder.LocalApplicationData}
                from sub in new[]{@"Microsoft\Edge\Application\msedge.exe",@"Google\Chrome\Application\chrome.exe"}
                select Path.Combine(Environment.GetFolderPath(root),sub);
            var exe=paths.FirstOrDefault(File.Exists) ?? throw new FileNotFoundException("Microsoft Edge / Google Chrome");
            var folder=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Typefly","DeskBrowser",Path.GetFileNameWithoutExtension(exe));
            var start=new ProcessStartInfo(exe){UseShellExecute=false};
            start.ArgumentList.Add("--user-data-dir="+folder);
            start.ArgumentList.Add("--no-first-run");
            start.ArgumentList.Add("--new-window");
            start.ArgumentList.Add("about:blank");
            Process.Start(start)?.Dispose();
        } catch(Exception x){MessageBox.Show(x.Message,"Typefly Desk");}
    }
}

internal static class MovieControl
{
    private static WindowMovie? active;
    private static Task<string>? saving;
    private static bool quitting;
    internal static string Label=>active==null?DeskText.T("录制当前任务窗口…","Record task window…"):DeskText.T("停止录制并保存","Stop recording and save");
    internal static async void Toggle(){
        if(active!=null){active.Stop();return;}
        if(quitting)return;
        try {
            var h=Guide.Shared.MovieTarget();
            var stamp=WindowStamp.Take(h);
            var movie=new WindowMovie(h);
            if(MessageBox.Show(DeskText.T("仅录制此窗口（无声音）。最小化、调整大小或关闭窗口会停止录制。视频保存在「视频」中的 Typefly Desk 文件夹。","Record only this window without audio. Minimizing, resizing or closing it stops capture. Saved under Videos / Typefly Desk.")+"\n\n"+stamp.Title,"Typefly Desk",MessageBoxButtons.OKCancel,MessageBoxIcon.Information)!=DialogResult.OK || !stamp.Valid(h) || active!=null || quitting) return;
            active=movie;
            saving=Task.Run(movie.Save);
            var path=await saving;
            if(!quitting) MessageBox.Show(path,"Typefly Desk");
        } catch(Exception e){if(!quitting)MessageBox.Show(e.Message,"Typefly Desk");}
        finally {active=null;saving=null;}
    }
    internal static async void Exit(Action quit){
        if(quitting)return;
        quitting=true;
        active?.Stop();
        if(saving!=null)try{await saving;}catch(Exception e){Log.Write("recording: "+e.GetType().Name);}
        quit();
    }
}
