using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using Microsoft.Win32.SafeHandles;

public static class AudioSessionProbe
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    private class EnumeratorClass {}
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface Enumerator
    {
        void EnumAudioEndpoints(int flow, int mask, out IntPtr devices);
        void GetDefaultAudioEndpoint(int flow, int role, out Endpoint device);
        void GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out Endpoint device);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface Endpoint
    {
        void Activate(ref Guid iid, int context, IntPtr parameters, [MarshalAs(UnmanagedType.IUnknown)] out object result);
    }
    [ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface SessionManager
    {
        void GetAudioSessionControl(IntPtr id, int flags, out IntPtr control);
        void GetSimpleAudioVolume(IntPtr id, int flags, out IntPtr volume);
        void GetSessionEnumerator(out SessionList sessions);
    }
    [ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface SessionList
    {
        void GetCount(out int count);
        void GetSession(int index, [MarshalAs(UnmanagedType.IUnknown)] out object session);
    }
    [ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface Session
    {
        void GetState(out int state);
        void GetDisplayName(out IntPtr value);
        void SetDisplayName(IntPtr value, IntPtr context);
        void GetIconPath(out IntPtr value);
        void SetIconPath(IntPtr value, IntPtr context);
        void GetGroupingParam(out Guid value);
        void SetGroupingParam(IntPtr value, IntPtr context);
        void RegisterAudioSessionNotification(IntPtr value);
        void UnregisterAudioSessionNotification(IntPtr value);
        void GetSessionIdentifier(out IntPtr value);
        void GetSessionInstanceIdentifier(out IntPtr value);
        void GetProcessId(out uint process);
    }
    private const uint ProcessQueryLimitedInformation = 0x1000;

    [DllImport("kernel32.dll")]
    private static extern SafeProcessHandle OpenProcess(uint access, bool inheritHandle, uint processId);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern bool QueryFullProcessImageNameW(
        SafeProcessHandle process, uint flags, StringBuilder path, ref int size);

    public static bool MatchesProcessImage(uint processId, string expectedPath)
    {
        using (var process = OpenProcess(ProcessQueryLimitedInformation, false, processId))
        {
            if (process.IsInvalid) return false;
            // A longer path cannot be an exact match.
            var path = new StringBuilder(expectedPath.Length + 1);
            int size = path.Capacity;
            return QueryFullProcessImageNameW(process, 0, path, ref size)
                && string.Equals(path.ToString(), expectedPath, StringComparison.OrdinalIgnoreCase);
        }
    }

    public static uint[] ActiveProcesses(string endpoint)
    {
        var enumerator = (Enumerator)new EnumeratorClass();
        try
        {
            enumerator.GetDevice(endpoint, out Endpoint device);
            try
            {
                Guid managerId = typeof(SessionManager).GUID;
                device.Activate(ref managerId, 23, IntPtr.Zero, out object manager);
                try
                {
                    ((SessionManager)manager).GetSessionEnumerator(out SessionList sessions);
                    try
                    {
                        var result = new List<uint>();
                        sessions.GetCount(out int count);
                        for (int i = 0; i < count; i++)
                        {
                            sessions.GetSession(i, out object unknown);
                            try
                            {
                                var session = (Session)unknown;
                                session.GetState(out int state);
                                if (state == 1)
                                {
                                    session.GetProcessId(out uint process);
                                    result.Add(process);
                                }
                            }
                            finally { Marshal.ReleaseComObject(unknown); }
                        }
                        return result.ToArray();
                    }
                    finally { Marshal.ReleaseComObject(sessions); }
                }
                finally { Marshal.ReleaseComObject(manager); }
            }
            finally { Marshal.ReleaseComObject(device); }
        }
        finally { Marshal.ReleaseComObject(enumerator); }
    }
}
