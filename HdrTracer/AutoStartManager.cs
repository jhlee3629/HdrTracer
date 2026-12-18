using System.Diagnostics;

namespace HdrTracer.App;

internal static class AutoStartManager
{
    private const string TaskName = "HdrTracer AutoStart";
    public const string Arg = "--autostart";

    public static bool IsRegistered()
        => RunSchtasks($"/Query /TN \"{TaskName}\"") == 0;

    public static bool Register()
    {
        string exe = Environment.ProcessPath ?? "";
        if (string.IsNullOrEmpty(exe)) return false;
        return RunSchtasks($"/Create /TN \"{TaskName}\" /TR \"\\\"{exe}\\\" {Arg}\" /SC ONLOGON /RL HIGHEST /F") == 0;
    }

    public static void EnsureArgument()
    {
        string? xml = RunSchtasksOutput($"/Query /TN \"{TaskName}\" /XML");
        if (xml is null) return;
        if (xml.Replace("\0", "").Contains(Arg, StringComparison.OrdinalIgnoreCase)) return;
        Register();
    }

    public static bool Unregister()
    {
        if (!IsRegistered()) return true;
        return RunSchtasks($"/Delete /TN \"{TaskName}\" /F") == 0;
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
