using HdrTracer.Core;

namespace HdrTracer.App;

internal sealed class HelperService : System.ServiceProcess.ServiceBase
{
    public const string Name = "HdrTracerHelper";

    private CancellationTokenSource? _cts;
    private Task? _run;

    public HelperService()
    {
        ServiceName = Name;
        CanStop = true;
        CanShutdown = true;
        AutoLog = false;
    }

    protected override void OnStart(string[] args)
    {
        _cts = new CancellationTokenSource();
        _run = Task.Run(() => HelperServer.RunAsync(_cts.Token));
    }

    protected override void OnStop()
    {
        _cts?.Cancel();
        try { _run?.Wait(3000); } catch { }
    }

    protected override void OnShutdown() => OnStop();
}
