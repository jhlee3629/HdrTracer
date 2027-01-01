using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace HdrTracer.Core;

public sealed class UsnJournalMonitor : IDisposable
{
    private readonly FileIndex _index;
    private readonly string _driveLetter;
    private readonly SafeFileHandle _handle;
    public SafeFileHandle VolumeHandle => _handle;
    private readonly ulong _journalId;
    private readonly CancellationTokenSource _cts = new();
    private Thread? _thread;
    private volatile uint _nativeThreadId;

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr OpenThread(uint access, bool inherit, uint threadId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool CancelSynchronousIo(IntPtr thread);

    [DllImport("kernel32.dll")]
    private static extern bool CloseHandle(IntPtr handle);
    private long _nextUsn;
    public long CurrentUsn => Interlocked.Read(ref _nextUsn);
    public ulong JournalId => _journalId;

    public long EventsProcessed;
    public long EntriesAdded;
    public long EntriesRemoved;
    public long EntriesRenamed;

    public event Action? IndexChanged;
    public event Action? MetadataChanged;
    private bool _metaTouched;

    private bool _supported = true;
    public bool IsSupported => _supported;

    private HelperClient? _client;
    public static volatile int HelperPollMs = 500;

    public UsnJournalMonitor(FileIndex index, string driveLetter, long resumeUsn = 0, ulong resumeJournalId = 0)
    {
        _index = index;
        _driveLetter = driveLetter;

        if (HelperLink.Active)
        {
            _handle = new SafeFileHandle(IntPtr.Zero, false);
            _client = HelperLink.Connect();
            HelperJournalInfo info;
            try
            {
                info = _client.QueryJournal(driveLetter);
            }
            catch
            {
                _journalId = 0;
                _nextUsn = 0;
                _supported = false;
                return;
            }
            _journalId = info.JournalId;
            _nextUsn = resumeUsn > 0 && resumeJournalId == info.JournalId
                       && resumeUsn >= info.LowestValidUsn && resumeUsn <= info.NextUsn
                ? resumeUsn
                : info.NextUsn;
            return;
        }

        _handle = Native.CreateFile(
            $@"\\.\{driveLetter}",
            Native.GENERIC_READ,
            Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE,
            IntPtr.Zero,
            Native.OPEN_EXISTING,
            0,
            IntPtr.Zero);

        if (_handle.IsInvalid)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());

        bool ok = Native.DeviceIoControlQuery(
            _handle,
            Native.FSCTL_QUERY_USN_JOURNAL,
            IntPtr.Zero, 0,
            out Native.USN_JOURNAL_DATA_V0 data,
            (uint)Marshal.SizeOf<Native.USN_JOURNAL_DATA_V0>(),
            out _, IntPtr.Zero);

        if (!ok)
        {
            _journalId = 0;
            _nextUsn = 0;
            _supported = false;
            return;
        }

        _journalId = data.UsnJournalID;
        _nextUsn = resumeUsn > 0 && resumeJournalId == data.UsnJournalID
                   && resumeUsn >= data.LowestValidUsn && resumeUsn <= data.NextUsn
            ? resumeUsn
            : data.NextUsn;
    }

    public void Start()
    {
        if (!_supported) return;
        _thread = new Thread(RunLoop) { IsBackground = true, Name = "UsnJournalMonitor" };
        _thread.Start();
    }

    private unsafe void RunHelperLoop()
    {
        const int BufferSize = 64 * 1024;
        var buffer = new byte[BufferSize];
        var token = _cts.Token;

        fixed (byte* outPtr = buffer)
        {
            while (!token.IsCancellationRequested)
            {
                int status;
                int bytesReturned;
                try
                {
                    status = _client!.ReadJournal(_driveLetter, _journalId, _nextUsn, 0xFFFFFFFF, true, buffer, out bytesReturned);
                }
                catch
                {
                    if (token.WaitHandle.WaitOne(2000)) break;
                    try
                    {
                        var fresh = HelperLink.Connect();
                        var old = _client;
                        _client = fresh;
                        old?.Dispose();
                    }
                    catch { }
                    continue;
                }

                if (status != 0 || bytesReturned < 8)
                {
                    if (token.WaitHandle.WaitOne(500)) break;
                    continue;
                }

                long newNextUsn = *(long*)outPtr;
                bool moved = newNextUsn != _nextUsn;

                byte* p = outPtr + 8;
                byte* end = outPtr + bytesReturned;

                bool anyChange = false;
                while (p < end)
                {
                    var rec = (Native.USN_RECORD_V2*)p;
                    if (rec->RecordLength == 0) break;

                    if (ProcessRecord(rec, p)) anyChange = true;
                    p += rec->RecordLength;
                }

                _nextUsn = newNextUsn;

                if (anyChange) IndexChanged?.Invoke();
                if (_metaTouched)
                {
                    _metaTouched = false;
                    MetadataChanged?.Invoke();
                }

                if (!moved || bytesReturned < BufferSize / 2)
                {
                    if (token.WaitHandle.WaitOne(HelperPollMs)) break;
                }
            }
        }
    }

    private unsafe void RunLoop()
    {
        if (_client is not null)
        {
            RunHelperLoop();
            return;
        }

        const int BufferSize = 64 * 1024;
        var buffer = new byte[BufferSize];
        var token = _cts.Token;
        _nativeThreadId = GetCurrentThreadId();

        while (!token.IsCancellationRequested)
        {
            var readData = new Native.READ_USN_JOURNAL_DATA_V0
            {
                StartUsn          = _nextUsn,
                ReasonMask        = 0xFFFFFFFF,
                ReturnOnlyOnClose = 1,
                Timeout           = 1,
                BytesToWaitFor    = 1,
                UsnJournalID      = _journalId
            };

            fixed (byte* outPtr = buffer)
            {
                bool ok = Native.DeviceIoControlReadJournal(
                    _handle,
                    Native.FSCTL_READ_USN_JOURNAL,
                    ref readData,
                    (uint)Marshal.SizeOf<Native.READ_USN_JOURNAL_DATA_V0>(),
                    (IntPtr)outPtr,
                    BufferSize,
                    out uint bytesReturned,
                    IntPtr.Zero);

                if (!ok)
                {
                    int err = Marshal.GetLastWin32Error();
                    if (err == 38 || err == 258) continue;
                    if (token.IsCancellationRequested) break;
                    Thread.Sleep(100);
                    continue;
                }

                if (bytesReturned < 8) continue;

                long newNextUsn = *(long*)outPtr;

                byte* p = outPtr + 8;
                byte* end = outPtr + bytesReturned;

                bool anyChange = false;
                while (p < end)
                {
                    var rec = (Native.USN_RECORD_V2*)p;
                    if (rec->RecordLength == 0) break;

                    if (ProcessRecord(rec, p)) anyChange = true;
                    p += rec->RecordLength;
                }

                _nextUsn = newNextUsn;

                if (anyChange) IndexChanged?.Invoke();
                if (_metaTouched)
                {
                    _metaTouched = false;
                    MetadataChanged?.Invoke();
                }
            }
        }
    }

    private const uint MetadataReasons = 0x1 | 0x2 | 0x4 | 0x8000 | Native.USN_REASON_FILE_CREATE | Native.USN_REASON_RENAME_NEW_NAME;
    private const uint HardLinkChange = 0x00010000;
    private const uint BasicInfoChange = 0x00008000;

    private unsafe bool ProcessRecord(Native.USN_RECORD_V2* rec, byte* recStart)
    {
        uint reason = rec->Reason;

        char* namePtr = (char*)(recStart + rec->FileNameOffset);
        int nameLen = rec->FileNameLength / 2;
        bool isDir = (rec->FileAttributes & 0x10) != 0;
        bool changed = false;

        lock (_index)
        {
            if ((reason & Native.USN_REASON_FILE_DELETE) != 0)
            {
                _index.RemoveByMftRef(rec->FileReferenceNumber);
                EntriesRemoved++;
                changed = true;
            }
            else if ((reason & Native.USN_REASON_RENAME_NEW_NAME) != 0)
            {
                _index.RenameByMftRef(rec->FileReferenceNumber, namePtr, nameLen,
                                      rec->ParentFileReferenceNumber);
                EntriesRenamed++;
                changed = true;
            }
            else if ((reason & Native.USN_REASON_FILE_CREATE) != 0)
            {
                bool isHiddenSystem = (rec->FileAttributes & 0x2) != 0
                                   && (rec->FileAttributes & 0x4) != 0;
                _index.AddAndLink(namePtr, nameLen,
                    rec->FileReferenceNumber, rec->ParentFileReferenceNumber,
                    isDir, 0, isHiddenSystem);
                EntriesAdded++;
                changed = true;
            }
            else if ((reason & HardLinkChange) != 0)
            {
                if (_index.ApplyHardLinkChange(namePtr, nameLen,
                        rec->FileReferenceNumber, rec->ParentFileReferenceNumber))
                    changed = true;
            }

            if ((reason & Native.USN_REASON_FILE_DELETE) == 0 && (reason & BasicInfoChange) != 0
                && _index.ApplyHiddenSystem(rec->FileReferenceNumber,
                       (rec->FileAttributes & 0x2) != 0 && (rec->FileAttributes & 0x4) != 0))
                changed = true;

            if ((reason & Native.USN_REASON_FILE_DELETE) == 0 && (reason & MetadataReasons) != 0)
            {
                _index.RefreshMetadataByMftRef(rec->FileReferenceNumber);
                _metaTouched = true;
            }

            if (changed)
            {
                _index.RefreshMetadataByMftRef(rec->ParentFileReferenceNumber);
                _metaTouched = true;
            }
        }
        EventsProcessed++;
        return changed;
    }

    public void Dispose()
    {
        _cts.Cancel();
        var thread = _thread;
        if (thread is not null)
        {
            IntPtr th = _nativeThreadId != 0 ? OpenThread(0x0001, false, _nativeThreadId) : IntPtr.Zero;
            try
            {
                var sw = System.Diagnostics.Stopwatch.StartNew();
                while (thread.IsAlive && sw.ElapsedMilliseconds < 2000)
                {
                    if (th != IntPtr.Zero) CancelSynchronousIo(th);
                    thread.Join(20);
                }
            }
            finally
            {
                if (th != IntPtr.Zero) CloseHandle(th);
            }
        }
        if (!_handle.IsInvalid && !_handle.IsClosed)
            _handle.Dispose();
        _client?.Dispose();
        _cts.Dispose();
    }
}