using System;
using System.Diagnostics;
using System.Runtime.InteropServices;

// Reads how loud one program is playing right now (Windows Core Audio).
public static class AppAudio {
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class Enumerator { }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        int EnumAudioEndpoints(int flow, int mask, out IMMDeviceCollection devices);
    }
    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        int GetCount(out int count);
        int Item(int index, out IMMDevice device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        int Activate(ref Guid iid, int clsctx, IntPtr p, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    }
    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionManager2 {
        int GetAudioSessionControl(IntPtr a, int b, IntPtr c);
        int GetSimpleAudioVolume(IntPtr a, int b, IntPtr c);
        int GetSessionEnumerator(out IAudioSessionEnumerator sessions);
    }
    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionEnumerator {
        int GetCount(out int count);
        int GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
    }
    [ComImport, Guid("bfb7ff88-7239-4fc9-8fa2-07c950be9c6d"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioSessionControl2 {
        int GetState(out int state);
        int GetDisplayName(out IntPtr name);
        int SetDisplayName(IntPtr name, IntPtr ctx);
        int GetIconPath(out IntPtr path);
        int SetIconPath(IntPtr path, IntPtr ctx);
        int GetGroupingParam(out Guid param);
        int SetGroupingParam(IntPtr param, IntPtr ctx);
        int RegisterAudioSessionNotification(IntPtr n);
        int UnregisterAudioSessionNotification(IntPtr n);
        int GetSessionIdentifier(out IntPtr id);
        int GetSessionInstanceIdentifier(out IntPtr id);
        int GetProcessId(out uint pid);
    }
    [ComImport, Guid("C02216F6-8C67-4B5B-9D00-D008E73E0064"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioMeterInformation {
        int GetPeakValue(out float peak);
    }

    // Loudest microphone input level (0..1) across active capture devices: tells when you are talking.
    public static float MicPeak() {
        float loudest = 0;
        IMMDeviceCollection devices;
        ((IMMDeviceEnumerator)new Enumerator()).EnumAudioEndpoints(1, 1, out devices);   // capture, active
        int n; devices.GetCount(out n);
        for (int d = 0; d < n; d++) {
            IMMDevice device; devices.Item(d, out device);
            Guid iid = typeof(IAudioMeterInformation).GUID; object o;
            if (device.Activate(ref iid, 23, IntPtr.Zero, out o) != 0) continue;
            float peak; ((IAudioMeterInformation)o).GetPeakValue(out peak);
            if (peak > loudest) loudest = peak;
        }
        return loudest;
    }

    // Loudest output level (0..1) of any process with this name; -1 if it has no audio session.
    public static float Peak(string processName) {
        float loudest = -1;
        IMMDeviceCollection devices;
        ((IMMDeviceEnumerator)new Enumerator()).EnumAudioEndpoints(0, 1, out devices);
        int deviceCount; devices.GetCount(out deviceCount);
        for (int d = 0; d < deviceCount; d++) {
            IMMDevice device; devices.Item(d, out device);
            Guid iid = typeof(IAudioSessionManager2).GUID; object o;
            if (device.Activate(ref iid, 23, IntPtr.Zero, out o) != 0) continue;
            IAudioSessionEnumerator sessions; ((IAudioSessionManager2)o).GetSessionEnumerator(out sessions);
            int count; sessions.GetCount(out count);
            for (int i = 0; i < count; i++) {
                object s; sessions.GetSession(i, out s);
                uint pid; ((IAudioSessionControl2)s).GetProcessId(out pid);
                try {
                    if (!Process.GetProcessById((int)pid).ProcessName.Equals(processName, StringComparison.OrdinalIgnoreCase)) continue;
                } catch (ArgumentException) { continue; }
                float peak; ((IAudioMeterInformation)s).GetPeakValue(out peak);
                if (peak > loudest) loudest = peak;
            }
        }
        return loudest;
    }
}
