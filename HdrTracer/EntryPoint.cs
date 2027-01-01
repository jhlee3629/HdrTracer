using System.Diagnostics;
using System.Security.Principal;
using HdrTracer.Core;

namespace HdrTracer.App;

public static class EntryPoint
{
    [STAThread]
    public static int Main(string[] args)
    {
        if (args.Length > 0)
        {
            switch (args[0].ToLowerInvariant())
            {
                case "--helper":
                    System.ServiceProcess.ServiceBase.Run(new HelperService());
                    return 0;
                case "--helper-console":
                    HelperServer.RunAsync(CancellationToken.None).GetAwaiter().GetResult();
                    return 0;
                case "--install-helper":
                    return ModeManager.IsElevated() ? ModeManager.InstallHelper(args.Length > 1 ? args[1] : "en") : 5;
                case "--remove-helper":
                    return ModeManager.IsElevated() ? ModeManager.RemoveHelper(keepAutoStart: true) : 5;
                case "--uninstall":
                    return ModeManager.IsElevated() ? ModeManager.RemoveHelper(keepAutoStart: false) : 5;
                case "--switch-mode":
                    return ModeManager.RunSwitch(args);
                case "--helper-test":
                    if (args.Length < 2) return 2;
                    bool direct = args.Skip(2).Any(a => string.Equals(a, "--direct", StringComparison.OrdinalIgnoreCase));
                    var drives = args.Skip(2).Where(a => a.Length == 2 && a[1] == ':').ToArray();
                    return HelperSelfTest.Run(args[1], direct, drives);
            }
        }

        if (!IsElevated())
        {
            if (HelperLink.Probe(HelperStarting() ? 10000 : 0)) HelperLink.Enable();
            else return RelaunchElevated(args);
        }

        return RunApp();
    }

    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    private static int RunApp()
    {
        var app = new App();
        app.InitializeComponent();
        return app.Run();
    }

    private static bool IsElevated()
    {
        using var id = WindowsIdentity.GetCurrent();
        return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator);
    }

    private static bool HelperStarting()
    {
        try
        {
            using var sc = new System.ServiceProcess.ServiceController(HelperService.Name);
            var st = sc.Status;
            return st == System.ServiceProcess.ServiceControllerStatus.Running
                || st == System.ServiceProcess.ServiceControllerStatus.StartPending
                || st == System.ServiceProcess.ServiceControllerStatus.ContinuePending;
        }
        catch
        {
            return false;
        }
    }

    private static int RelaunchElevated(string[] args)
    {
        try
        {
            Process.Start(new ProcessStartInfo(Environment.ProcessPath!)
            {
                UseShellExecute = true,
                Verb = "runas",
                Arguments = string.Join(" ", args.Select(Quote))
            });
        }
        catch { }
        return 0;
    }

    private static string Quote(string a)
        => a.Length > 0 && !a.Contains(' ') && !a.Contains('"') ? a : "\"" + a.Replace("\"", "\\\"") + "\"";
}
