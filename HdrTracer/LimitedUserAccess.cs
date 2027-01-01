using System.Runtime.InteropServices;

namespace HdrTracer.App;

internal static class LimitedUserAccess
{
    private const uint TOKEN_DUPLICATE = 0x0002;
    private const uint TOKEN_QUERY = 0x0008;
    private const int SecurityIdentification = 1;
    private const int ErrorAccessDenied = 5;
    private const int TokenElevationType = 18;
    private const int TokenLinkedToken = 19;
    private const int TokenElevationTypeFull = 2;
    private const uint SecurityInfo = 0x1 | 0x2 | 0x4;
    private const uint FileGenericRead = 0x120089;

    [StructLayout(LayoutKind.Sequential)]
    private struct GenericMapping
    {
        public uint Read, Write, Execute, All;
    }

    [DllImport("kernel32.dll")]
    private static extern IntPtr GetCurrentProcess();

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool DuplicateToken(IntPtr token, int level, out IntPtr duplicate);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr token, int cls, out int value, int length, out int returned);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool GetTokenInformation(IntPtr token, int cls, out IntPtr value, int length, out int returned);

    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
    private static extern bool GetFileSecurityW(string name, uint info, byte[]? descriptor, uint length, out uint needed);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool AccessCheck(byte[] descriptor, IntPtr token, uint desired, ref GenericMapping mapping,
        byte[] privileges, ref uint privilegesLength, out uint granted, [MarshalAs(UnmanagedType.Bool)] out bool status);

    private static readonly bool Elevated = ModeManager.IsElevated();
    private static readonly Lazy<IntPtr> LimitedToken = new(GetLimitedToken);

    public static bool[] CanRead(IReadOnlyList<string> paths)
    {
        var result = new bool[paths.Count];
        IntPtr token = LimitedToken.Value;
        if (token == IntPtr.Zero)
        {
            Array.Fill(result, true);
            return result;
        }
        Parallel.For(0, paths.Count, i => result[i] = Check(paths[i], token));
        return result;
    }

    private static IntPtr GetLimitedToken()
    {
        if (!Elevated)
        {
            if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY | TOKEN_DUPLICATE, out IntPtr self)) return IntPtr.Zero;
            return DuplicateToken(self, SecurityIdentification, out IntPtr duplicate) ? duplicate : IntPtr.Zero;
        }
        if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, out IntPtr own)) return IntPtr.Zero;
        if (!GetTokenInformation(own, TokenElevationType, out int type, sizeof(int), out _)) return IntPtr.Zero;
        if (type != TokenElevationTypeFull) return IntPtr.Zero;
        return GetTokenInformation(own, TokenLinkedToken, out IntPtr linked, IntPtr.Size, out _) ? linked : IntPtr.Zero;
    }

    private static bool Check(string path, IntPtr token)
    {
        string p = path.Length >= 248 && !path.StartsWith(@"\\?\") ? @"\\?\" + path : path;

        GetFileSecurityW(p, SecurityInfo, null, 0, out uint needed);
        if (needed == 0) return Elevated || Marshal.GetLastWin32Error() != ErrorAccessDenied;
        var descriptor = new byte[needed];
        if (!GetFileSecurityW(p, SecurityInfo, descriptor, needed, out _))
            return Elevated || Marshal.GetLastWin32Error() != ErrorAccessDenied;

        var mapping = new GenericMapping { Read = 0x120089, Write = 0x120116, Execute = 0x1200A0, All = 0x1F01FF };
        var privileges = new byte[256];
        uint privilegesLength = (uint)privileges.Length;
        if (!AccessCheck(descriptor, token, FileGenericRead, ref mapping, privileges, ref privilegesLength, out _, out bool allowed))
            return true;
        return allowed;
    }
}
