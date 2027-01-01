using System.Diagnostics;

namespace HdrTracer.App;

internal static class AutoStartManager
{
    private const string TaskName = "HdrTracer AutoStart";
    public const string Arg = "--autostart";

    private const string RunKeyPath = @"Software\Microsoft\Windows\CurrentVersion\Run";
    private const string RunValueName = "HdrTracer";

    public static bool IsRegistered()
        => RunValueExists() || TaskExists();

    public static bool TaskExists()
        => RunSchtasks($"/Query /TN \"{TaskName}\"") == 0;

    public static bool Register()
    {
        if (ModeManager.HelperInstalled())
        {
            if (TaskExists()) DeleteTask();
            return SetRunValue();
        }
        DeleteRunValue();
        return RegisterTask();
    }

    public static bool RegisterTask()
    {
        string exe = Environment.ProcessPath ?? "";
        if (string.IsNullOrEmpty(exe)) return false;
        return RunSchtasks($"/Create /TN \"{TaskName}\" /TR \"\\\"{exe}\\\" {Arg}\" /SC ONLOGON /RL HIGHEST /F") == 0;
    }

    public static bool DeleteTask()
        => !TaskExists() || RunSchtasks($"/Delete /TN \"{TaskName}\" /F") == 0;

    public static bool RunValueExists()
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RunKeyPath);
            return key?.GetValue(RunValueName) is not null;
        }
        catch
        {
            return false;
        }
    }

    public static bool SetRunValue()
    {
        string exe = Environment.ProcessPath ?? "";
        if (string.IsNullOrEmpty(exe)) return false;
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(RunKeyPath);
            key.SetValue(RunValueName, "\"" + exe + "\" " + Arg);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static bool DeleteRunValue()
    {
        try
        {
            using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(RunKeyPath, true);
            key?.DeleteValue(RunValueName, false);
            return true;
        }
        catch
        {
            return false;
        }
    }

    public static void EnsureArgument()
    {
        string? xml = RunSchtasksOutput($"/Query /TN \"{TaskName}\" /XML");
        if (xml is null) return;
        if (xml.Replace("\0", "").Contains(Arg, StringComparison.OrdinalIgnoreCase)) return;
        RegisterTask();
    }

    public static bool Unregister()
    {
        bool run = DeleteRunValue();
        return DeleteTask() && run;
    }

    private static string? RunSchtasksOutput(string args)
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", args)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using var p = Process.Start(psi);
            if (p is null) return null;
            var errTask = p.StandardError.ReadToEndAsync();
            string output = p.StandardOutput.ReadToEnd();
            if (!p.WaitForExit(10_000)) return null;
            errTask.Wait(1000);
            return p.ExitCode == 0 ? output : null;
        }
        catch { return null; }
    }

    private static int RunSchtasks(string args)
    {
        try
        {
            var psi = new ProcessStartInfo("schtasks.exe", args)
            {
                UseShellExecute = false,
                CreateNoWindow = true,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using var p = Process.Start(psi);
            if (p is null) return -1;
            if (!p.WaitForExit(10_000)) return -1;
            return p.ExitCode;
        }
        catch { return -1; }
    }
}
