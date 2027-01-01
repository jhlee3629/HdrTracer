namespace HdrTracer.Core;

public static class HelperLink
{
    private static volatile bool _active;
    private static HelperClient? _shared;
    private static readonly object _sharedLock = new();

    public static bool Active => _active;

    public static void Enable() => _active = true;

    public static bool Probe(int waitMs)
    {
        var sw = System.Diagnostics.Stopwatch.StartNew();
        while (true)
        {
            using (var c = HelperClient.TryConnect(300))
            {
                if (c is not null)
                {
                    try { if (c.Ping() == HelperServer.ProtocolVersion) return true; }
                    catch { }
                }
            }
            if (sw.ElapsedMilliseconds >= waitMs) return false;
            Thread.Sleep(300);
        }
    }

    public static HelperClient Connect()
        => HelperClient.TryConnect(5000) ?? throw new IOException("HdrTracer helper is not available");

    public static (FileIndex Index, ulong JournalId, long StartUsn) BuildIndex(string drive)
    {
        using var client = Connect();
        return client.BuildIndex(drive);
    }

    public static bool RecordMeta(string drive, ulong mftRef, ulong parentRef, ReadOnlySpan<char> name, out long size, out long ticks)
    {
        size = 0;
        ticks = 0;
        lock (_sharedLock)
        {
            for (int attempt = 0; attempt < 2; attempt++)
            {
                try
                {
                    _shared ??= Connect();
                    return _shared.RecordMeta(drive, mftRef, parentRef, name, out size, out ticks);
                }
                catch
                {
                    _shared?.Dispose();
                    _shared = null;
                }
            }
        }
        return false;
    }
}
