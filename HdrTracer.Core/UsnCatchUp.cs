using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace HdrTracer.Core;

public static class UsnCatchUp
{
    public static (long NewLastUsn, int Changes) Apply(FileIndex index, string driveLetter, ulong journalId, long fromUsn)
    {
        if (journalId == 0)
            throw new InvalidOperationException("No journal info in cache");

        if (HelperLink.Active)
            return ApplyViaHelper(index, driveLetter, journalId, fromUsn);

        using var handle = Native.CreateFile(
            $@"\\.\{driveLetter}",
            Native.GENERIC_READ,
            Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE,
            IntPtr.Zero,
            Native.OPEN_EXISTING,
            0,
            IntPtr.Zero);

        if (handle.IsInvalid)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());

        var jdata = new Native.USN_JOURNAL_DATA_V0();
        bool ok = Native.DeviceIoControlQuery(
            handle, Native.FSCTL_QUERY_USN_JOURNAL,
            IntPtr.Zero, 0,
            out jdata, (uint)Marshal.SizeOf<Native.USN_JOURNAL_DATA_V0>(),
            out _, IntPtr.Zero);
        if (!ok)
            throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());

        if (jdata.UsnJournalID != journalId)
        {
            throw new InvalidOperationException("USN Journal ID mismatch");
        }

        if (fromUsn < jdata.LowestValidUsn)
        {
            throw new InvalidOperationException("Cached USN is too old");
        }

        long currentUsn = fromUsn;
        long endUsn = jdata.NextUsn;
        int changes = 0;

        const int BufferSize = 256 * 1024;
        var buffer = new byte[BufferSize];
        var refresh = new HashSet<ulong>();

        unsafe
        {
            fixed (byte* outPtr = buffer)
            {
                while (currentUsn < endUsn)
                {
                    var readData = new Native.READ_USN_JOURNAL_DATA_V0
                    {
                        StartUsn          = currentUsn,
                        ReasonMask        = 0xFFFFFFFF,
                        ReturnOnlyOnClose = 1,
                        Timeout           = 0,
                        BytesToWaitFor    = 0,
                        UsnJournalID      = journalId
                    };

                    bool okRead = Native.DeviceIoControlReadJournal(
                        handle,
                        Native.FSCTL_READ_USN_JOURNAL,
                        ref readData,
                        (uint)Marshal.SizeOf<Native.READ_USN_JOURNAL_DATA_V0>(),
                        (IntPtr)outPtr,
                        BufferSize,
                        out uint bytesReturned,
                        IntPtr.Zero);

                    if (!okRead || bytesReturned < 8) break;

                    long newCurrent = *(long*)outPtr;
                    if (newCurrent <= currentUsn) break;
                    currentUsn = newCurrent;

                    byte* p = outPtr + 8;
                    byte* end = outPtr + bytesReturned;

                    while (p < end)
                    {
                        var rec = (Native.USN_RECORD_V2*)p;
                        if (rec->RecordLength == 0) break;

                        ProcessRecord(index, rec, p, refresh);
                        changes++;
                        p += rec->RecordLength;
                    }
                }
            }
        }

        foreach (ulong mftRef in refresh)
            index.RefreshMetadataByMftRef(mftRef);

        return (endUsn, changes);
    }

    private static unsafe (long NewLastUsn, int Changes) ApplyViaHelper(FileIndex index, string driveLetter, ulong journalId, long fromUsn)
    {
        using var client = HelperLink.Connect();
        var jdata = client.QueryJournal(driveLetter);

        if (jdata.JournalId != journalId)
            throw new InvalidOperationException("USN Journal ID mismatch");

        if (fromUsn < jdata.LowestValidUsn)
            throw new InvalidOperationException("Cached USN is too old");

        long currentUsn = fromUsn;
        long endUsn = jdata.NextUsn;
        int changes = 0;

        var buffer = new byte[256 * 1024];
        var refresh = new HashSet<ulong>();

        fixed (byte* outPtr = buffer)
        {
            while (currentUsn < endUsn)
            {
                int status = client.ReadJournal(driveLetter, journalId, currentUsn, 0xFFFFFFFF, true, buffer, out int bytesReturned);
                if (status != 0 || bytesReturned < 8) break;

                long newCurrent = *(long*)outPtr;
                if (newCurrent <= currentUsn) break;
                currentUsn = newCurrent;

                byte* p = outPtr + 8;
                byte* end = outPtr + bytesReturned;

                while (p < end)
                {
                    var rec = (Native.USN_RECORD_V2*)p;
                    if (rec->RecordLength == 0) break;

                    ProcessRecord(index, rec, p, refresh);
                    changes++;
                    p += rec->RecordLength;
                }
            }
        }

        foreach (ulong mftRef in refresh)
            index.RefreshMetadataByMftRef(mftRef);

        return (endUsn, changes);
    }

    private const uint MetadataReasons = 0x1 | 0x2 | 0x4 | 0x8000 | Native.USN_REASON_FILE_CREATE;
    private const uint HardLinkChange = 0x00010000;
    private const uint BasicInfoChange = 0x00008000;

    private static unsafe void ProcessRecord(FileIndex index, Native.USN_RECORD_V2* rec, byte* recStart, HashSet<ulong> refresh)
    {
        uint reason = rec->Reason;
        char* namePtr = (char*)(recStart + rec->FileNameOffset);
        int nameLen = rec->FileNameLength / 2;
        bool isDir = (rec->FileAttributes & 0x10) != 0;
        bool isHiddenSystem = (rec->FileAttributes & 0x2) != 0 && (rec->FileAttributes & 0x4) != 0;

        if ((reason & Native.USN_REASON_FILE_DELETE) != 0)
        {
            index.RemoveByMftRef(rec->FileReferenceNumber);
        }
        else if ((reason & Native.USN_REASON_RENAME_NEW_NAME) != 0)
        {
            index.RenameByMftRef(rec->FileReferenceNumber, namePtr, nameLen,
                                 rec->ParentFileReferenceNumber);
        }
        else if ((reason & Native.USN_REASON_FILE_CREATE) != 0)
        {
            index.AddAndLink(namePtr, nameLen,
                rec->FileReferenceNumber, rec->ParentFileReferenceNumber,
                isDir, 0, isHiddenSystem);
        }
        else if ((reason & HardLinkChange) != 0)
        {
            if (index.ApplyHardLinkChange(namePtr, nameLen,
                    rec->FileReferenceNumber, rec->ParentFileReferenceNumber))
                refresh.Add(rec->ParentFileReferenceNumber);
        }

        if ((reason & Native.USN_REASON_FILE_DELETE) == 0 && (reason & BasicInfoChange) != 0)
            index.ApplyHiddenSystem(rec->FileReferenceNumber, isHiddenSystem);

        if ((reason & Native.USN_REASON_FILE_DELETE) == 0 && (reason & MetadataReasons) != 0)
            refresh.Add(rec->FileReferenceNumber);
        else if ((reason & Native.USN_REASON_FILE_DELETE) != 0)
            refresh.Remove(rec->FileReferenceNumber);

        if ((reason & (Native.USN_REASON_FILE_CREATE | Native.USN_REASON_FILE_DELETE | Native.USN_REASON_RENAME_NEW_NAME)) != 0)
            refresh.Add(rec->ParentFileReferenceNumber);
    }
}