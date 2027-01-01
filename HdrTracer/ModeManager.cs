using System.Diagnostics;
using System.Runtime.InteropServices;
using System.ServiceProcess;
using Loc = HdrTracer.Core.Localization;

namespace HdrTracer.App;

internal static class ModeManager
{
    private const uint ScManagerAll = 0xF003F;
    private const uint ServiceAll = 0xF01FF;
    private const uint OwnProcess = 0x10;
    private const uint AutoStart = 0x2;
    private const uint ErrorNormal = 0x1;
    private const uint NoChange = 0xFFFFFFFF;
    private const uint ConfigDescription = 1;

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct ServiceDescription { public string Description; }

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr OpenSCManager(string? machine, string? database, uint access);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr OpenService(IntPtr scm, string name, uint access);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern IntPtr CreateService(IntPtr scm, string name, string display, uint access, uint type, uint start,
        uint error, string path, string? group, IntPtr tag, string? deps, string? user, string? password);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool ChangeServiceConfig(IntPtr service, uint type, uint start, uint error, string? path,
        string? group, IntPtr tag, string? deps, string? user, string? password, string? display);

    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool ChangeServiceConfig2(IntPtr service, uint level, ref ServiceDescription info);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern bool DeleteService(IntPtr service);

    [DllImport("advapi32.dll")]
    private static extern bool CloseServiceHandle(IntPtr handle);

    public static bool HelperInstalled()
    {
        try
        {
            using var sc = new ServiceController(HelperService.Name);
            _ = sc.Status;
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool IsElevated()
    {
        using var id = System.Security.Principal.WindowsIdentity.GetCurrent();
        return new System.Security.Principal.WindowsPrincipal(id).IsInRole(System.Security.Principal.WindowsBuiltInRole.Administrator);
    }

    public static int InstallHelper(string lang)
    {
        string exe = Environment.ProcessPath ?? "";
        if (exe.Length == 0) return 2;
        Loc.Current = Loc.FromCode(lang);
        string path = "\"" + exe + "\" --helper";
        string display = Loc.T("helper.name");
        var info = new ServiceDescription { Description = Loc.T("helper.desc") };

        StopHelper();

        IntPtr scm = OpenSCManager(null, null, ScManagerAll);
        if (scm == IntPtr.Zero) return Marshal.GetLastWin32Error();
        try
        {
            IntPtr svc = OpenService(scm, HelperService.Name, ServiceAll);
            if (svc == IntPtr.Zero)
            {
                svc = CreateService(scm, HelperService.Name, display, ServiceAll, OwnProcess, AutoStart, ErrorNormal,
                    path, null, IntPtr.Zero, null, null, null);
                if (svc == IntPtr.Zero) return Marshal.GetLastWin32Error();
            }
            else if (!ChangeServiceConfig(svc, OwnProcess, AutoStart, ErrorNormal, path, null, IntPtr.Zero, null, null, null, display))
            {
                int err = Marshal.GetLastWin32Error();
                CloseServiceHandle(svc);
                return err;
            }
            ChangeServiceConfig2(svc, ConfigDescription, ref info);
            CloseServiceHandle(svc);
        }
        finally
        {
            CloseServiceHandle(scm);
        }

        RunHidden("sc.exe", "failure " + HelperService.Name + " reset= 86400 actions= restart/5000/restart/5000/restart/30000");

        try
        {
            using var sc = new ServiceController(HelperService.Name);
            sc.Start();
            sc.WaitForStatus(ServiceControllerStatus.Running, TimeSpan.FromSeconds(20));
        }
        catch
        {
            return 1;
        }

        MoveAutoStart(toRunKey: true);
        SetRegMode("normal");
        return 0;
    }

    private static void SetRegMode(string mode)
    {
        try
        {
            using var key = Microsoft.Win32.Registry.LocalMachine.CreateSubKey(@"Software\HdrTracer");
            key.SetValue("Mode", mode);
        }
        catch { }
    }

    public static int RemoveHelper(bool keepAutoStart)
    {
        StopHelper();
        IntPtr scm = OpenSCManager(null, null, ScManagerAll);
        if (scm == IntPtr.Zero) return Marshal.GetLastWin32Error();
        try
        {
            IntPtr svc = OpenService(scm, HelperService.Name, ServiceAll);
            if (svc != IntPtr.Zero)
            {
                DeleteService(svc);
                CloseServiceHandle(svc);
            }
        }
        finally
        {
            CloseServiceHandle(scm);
        }

        if (keepAutoStart)
        {
            MoveAutoStart(toRunKey: false);
            SetRegMode("admin");
        }
        else
        {
            AutoStartManager.DeleteRunValue();
            AutoStartManager.DeleteTask();
        }
        return 0;
    }

    private static void StopHelper()
    {
        try
        {
            using var sc = new ServiceController(HelperService.Name);
            if (sc.Status != ServiceControllerStatus.Stopped)
            {
                sc.Stop();
                sc.WaitForStatus(ServiceControllerStatus.Stopped, TimeSpan.FromSeconds(20));
            }
        }
        catch { }
    }

    private static void MoveAutoStart(bool toRunKey)
    {
        if (toRunKey)
        {
            if (!AutoStartManager.TaskExists()) return;
            AutoStartManager.DeleteTask();
            AutoStartManager.SetRunValue();
        }
        else
        {
            if (!AutoStartManager.RunValueExists()) return;
            AutoStartManager.DeleteRunValue();
            AutoStartManager.RegisterTask();
        }
    }

    public static bool StartSwitch(bool toNormal)
    {
        try
        {
            var psi = new ProcessStartInfo(Environment.ProcessPath!)
            {
                UseShellExecute = true,
                Verb = "runas",
                Arguments = "--switch-mode " + (toNormal ? "normal " : "admin ") + Loc.ToCode(Loc.Current) + " " + Environment.ProcessId
            };
            return Process.Start(psi) is not null;
        }
        catch
        {
            return false;
        }
    }

    public static int RunSwitch(string[] args)
    {
        if (args.Length < 4 || !IsElevated()) return 5;
        bool toNormal = string.Equals(args[1], "normal", StringComparison.OrdinalIgnoreCase);
        if (int.TryParse(args[3], out int pid))
        {
            try
            {
                using var old = Process.GetProcessById(pid);
                old.WaitForExit(20000);
            }
            catch { }
        }

        int rc = toNormal ? InstallHelper(args[2]) : RemoveHelper(keepAutoStart: true);
        string exe = Environment.ProcessPath!;
        try
        {
            if (toNormal && rc == 0) Process.Start(new ProcessStartInfo("explorer.exe", "\"" + exe + "\"") { UseShellExecute = false });
            else Process.Start(new ProcessStartInfo(exe) { UseShellExecute = false });
        }
        catch { }
        return rc;
    }

    private static void RunHidden(string file, string args)
    {
        try
        {
            using var p = Process.Start(new ProcessStartInfo(file, args) { UseShellExecute = false, CreateNoWindow = true });
            p?.WaitForExit(10000);
        }
        catch { }
    }
}
