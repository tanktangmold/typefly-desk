using System.Runtime.InteropServices;

namespace TypeflyGuide;

/// 麦克风音量和名字（Windows Core Audio）：语音识别在听的时候，读默认麦克风的音量峰值（0–1）。
/// 只读音量，不录音、不保存声音
internal static class MicMeter
{
    private const int eCapture = 1, eConsole = 0, eCommunications = 2, CLSCTX_ALL = 23;

    /// 默认麦克风（「控制台」和「通讯」两个默认设备，可能是同一个）的名字；没有麦克风时是 null
    public static string? DeviceName()
    {
        try
        {
            var en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
            if (en.GetDefaultAudioEndpoint(eCapture, eConsole, out var dev) != 0 || dev == null) return null;
            return NameOf(dev);
        }
        catch { return null; }
    }

    /// 两个默认麦克风里音量大的那个（0–1）；读不到是 -1
    public static float Peak()
    {
        float best = -1;
        try
        {
            var en = (IMMDeviceEnumerator)new MMDeviceEnumeratorCom();
            foreach (var role in new[] { eConsole, eCommunications })
            {
                if (en.GetDefaultAudioEndpoint(eCapture, role, out var dev) != 0 || dev == null) continue;
                var iid = typeof(IAudioMeterInformation).GUID;
                if (dev.Activate(ref iid, CLSCTX_ALL, IntPtr.Zero, out var o) != 0 || o is not IAudioMeterInformation meter) continue;
                if (meter.GetPeakValue(out var p) == 0) best = Math.Max(best, p);
            }
        }
        catch { }
        return best;
    }

    private static string? NameOf(IMMDevice dev)
    {
        if (dev.OpenPropertyStore(0, out var store) != 0 || store == null) return null;
        var key = new PropertyKey { Fmtid = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"), Pid = 14 };   // PKEY_Device_FriendlyName
        if (store.GetValue(ref key, out var v) != 0) return null;
        try { return v.Vt == 31 && v.Pointer != IntPtr.Zero ? Marshal.PtrToStringUni(v.Pointer) : null; }
        finally { PropVariantClear(ref v); }
    }

    [DllImport("ole32.dll")] private static extern int PropVariantClear(ref PropVariant pv);

    [StructLayout(LayoutKind.Sequential)]
    private struct PropertyKey { public Guid Fmtid; public int Pid; }

    [StructLayout(LayoutKind.Sequential)]
    private struct PropVariant
    {
        public ushort Vt, R1, R2, R3;
        public IntPtr Pointer;
        public IntPtr Extra;
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class MMDeviceEnumeratorCom { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
        [PreserveSig] int RegisterEndpointNotificationCallback(IntPtr client);
        [PreserveSig] int UnregisterEndpointNotificationCallback(IntPtr client);
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int stgmAccess, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IPropertyStore
    {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetAt(int index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IAudioMeterInformation
    {
        [PreserveSig] int GetPeakValue(out float peak);
        [PreserveSig] int GetMeteringChannelCount(out int count);
        [PreserveSig] int GetChannelsPeakValues(int count, [Out] float[] peaks);
        [PreserveSig] int QueryHardwareSupport(out int mask);
    }
}
