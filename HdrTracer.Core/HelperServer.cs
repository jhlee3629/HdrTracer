using System.IO;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace HdrTracer.Core;

public static class HelperServer
{
    public const string PipeName = "HdrTracerHelper_8B5F3A2C";
    public const int ProtocolVersion = 1;

    internal const int OpPing = 1;
    internal const int OpBuildIndex = 2;
    internal const int OpQueryJournal = 3;
    internal const int OpReadJournal = 4;
    internal const int OpRecordMeta = 5;

    internal const int MaxJournalBytes = 1 << 20;
    internal const int MaxNameChars = 32768;

    public static async Task RunAsync(CancellationToken token)
    {
        bool first = true;
        while (!token.IsCancellationRequested)
        {
            var pipe = CreatePipe(first);
            first = false;
            try
            {
                await pipe.WaitForConnectionAsync(token).ConfigureAwait(false);
            }
            catch
            {
                pipe.Dispose();
                break;
            }
            _ = Task.Run(() => Serve(pipe));
        }
    }

    private static NamedPipeServerStream CreatePipe(bool first)
    {
        var ps = new PipeSecurity();
        ps.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.NetworkSid, null), PipeAccessRights.FullControl, AccessControlType.Deny));
        ps.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.LocalSystemSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        ps.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null), PipeAccessRights.FullControl, AccessControlType.Allow));
        ps.AddAccessRule(new PipeAccessRule(new SecurityIdentifier(WellKnownSidType.AuthenticatedUserSid, null), PipeAccessRights.ReadWrite, AccessControlType.Allow));
        var options = PipeOptions.Asynchronous | (first ? PipeOptions.FirstPipeInstance : PipeOptions.None);
        return NamedPipeServerStreamAcl.Create(PipeName, PipeDirection.InOut, NamedPipeServerStream.MaxAllowedServerInstances,
            PipeTransmissionMode.Byte, options, 1 << 16, 1 << 16, ps);
    }

    private static void Serve(NamedPipeServerStream pipe)
    {
        using (pipe)
        using (var buffered = new BufferedStream(new ChunkedWriteStream(pipe), 1 << 16))
        using (var br = new BinaryReader(pipe, Encoding.UTF8, true))
        using (var bw = new BinaryWriter(buffered, Encoding.UTF8, true))
        {
            string? checkedDrive = null;
            byte[] journalBuffer = [];
            try
            {
                while (pipe.IsConnected)
                {
                    int op;
                    try { op = br.ReadInt32(); }
                    catch (EndOfStreamException) { break; }

                    switch (op)
                    {
                        case OpPing: bw.Write(0); bw.Write(ProtocolVersion); break;
                        case OpBuildIndex: BuildIndex(br, bw); bw.Flush(); buffered.Flush(); ReleaseMemory(); break;
                        case OpQueryJournal: QueryJournal(br, bw); break;
                        case OpReadJournal: ReadJournal(br, bw, ref checkedDrive, ref journalBuffer); break;
                        case OpRecordMeta: RecordMeta(br, bw); break;
                        default: return;
                    }
                    bw.Flush();
                    buffered.Flush();
                }
            }
            catch { }
        }
    }

    internal static bool IsValidDrive(string drive)
    {
        if (drive.Length != 2 || drive[1] != ':' || !char.IsAsciiLetter(drive[0])) return false;
        try
        {
            var di = new DriveInfo(drive + "\\");
            if (di.DriveType != DriveType.Fixed && di.DriveType != DriveType.Removable) return false;
            return di.IsReady && string.Equals(di.DriveFormat, "NTFS", StringComparison.OrdinalIgnoreCase);
        }
        catch
        {
            return false;
        }
    }

    private static SafeFileHandle OpenVolume(string drive)
        => Native.CreateFile($@"\\.\{drive}", Native.GENERIC_READ, Native.FILE_SHARE_READ | Native.FILE_SHARE_WRITE,
            IntPtr.Zero, Native.OPEN_EXISTING, 0, IntPtr.Zero);

    private static void ReleaseMemory()
    {
        System.Runtime.GCSettings.LargeObjectHeapCompactionMode = System.Runtime.GCLargeObjectHeapCompactionMode.CompactOnce;
        GC.Collect(2, GCCollectionMode.Aggressive, true, true);
    }

    [System.Runtime.CompilerServices.MethodImpl(System.Runtime.CompilerServices.MethodImplOptions.NoInlining)]
    private static void BuildIndex(BinaryReader br, BinaryWriter bw)
    {
        string drive = br.ReadString();
        if (!IsValidDrive(drive)) { bw.Write(87); return; }

        FileIndex index;
        ulong journalId;
        long startUsn;
        try
        {
            (index, journalId, startUsn) = RawMftReader.BuildIndexWithJournalInfo(drive);
        }
        catch (UnauthorizedAccessException) { bw.Write(5); return; }
        catch (System.ComponentModel.Win32Exception ex) { bw.Write(ex.NativeErrorCode == 0 ? -1 : ex.NativeErrorCode); return; }
        catch { bw.Write(-1); return; }

        bw.Write(0);
        bw.Write(journalId);
        bw.Write(startUsn);
        index.WriteTo(bw);
    }

    private static void QueryJournal(BinaryReader br, BinaryWriter bw)
    {
        string drive = br.ReadString();
        if (!IsValidDrive(drive)) { bw.Write(87); return; }

        using var handle = OpenVolume(drive);
        if (handle.IsInvalid) { bw.Write(Marshal.GetLastWin32Error()); return; }

        bool ok = Native.DeviceIoControlQuery(handle, Native.FSCTL_QUERY_USN_JOURNAL, IntPtr.Zero, 0,
            out var data, (uint)Marshal.SizeOf<Native.USN_JOURNAL_DATA_V0>(), out _, IntPtr.Zero);
        if (!ok) { bw.Write(Marshal.GetLastWin32Error()); return; }

        bw.Write(0);
        bw.Write(data.UsnJournalID);
        bw.Write(data.FirstUsn);
        bw.Write(data.NextUsn);
        bw.Write(data.LowestValidUsn);
        bw.Write(data.MaxUsn);
    }

    private static unsafe void ReadJournal(BinaryReader br, BinaryWriter bw, ref string? checkedDrive, ref byte[] buffer)
    {
        string drive = br.ReadString();
        ulong journalId = br.ReadUInt64();
        long startUsn = br.ReadInt64();
        uint reasonMask = br.ReadUInt32();
        uint onlyOnClose = br.ReadUInt32();
        int maxBytes = Math.Clamp(br.ReadInt32(), 4096, MaxJournalBytes);
        if (drive != checkedDrive)
        {
            if (!IsValidDrive(drive)) { bw.Write(87); return; }
            checkedDrive = drive;
        }

        using var handle = OpenVolume(drive);
        if (handle.IsInvalid) { int error = Marshal.GetLastWin32Error(); checkedDrive = null; bw.Write(error); return; }

        var read = new Native.READ_USN_JOURNAL_DATA_V0
        {
            StartUsn = startUsn,
            ReasonMask = reasonMask,
            ReturnOnlyOnClose = onlyOnClose != 0 ? 1u : 0u,
            Timeout = 0,
            BytesToWaitFor = 0,
            UsnJournalID = journalId
        };

        if (buffer.Length < maxBytes) buffer = new byte[maxBytes];
        uint returned;
        bool ok;
        fixed (byte* p = buffer)
        {
            ok = Native.DeviceIoControlReadJournal(handle, Native.FSCTL_READ_USN_JOURNAL, ref read,
                (uint)Marshal.SizeOf<Native.READ_USN_JOURNAL_DATA_V0>(), (IntPtr)p, maxBytes, out returned, IntPtr.Zero);
        }
        if (!ok) { int error = Marshal.GetLastWin32Error(); checkedDrive = null; bw.Write(error); return; }

        bw.Write(0);
        bw.Write((int)returned);
        bw.Write(buffer, 0, (int)returned);
    }

    private static void RecordMeta(BinaryReader br, BinaryWriter bw)
    {
        string drive = br.ReadString();
        ulong mftRef = br.ReadUInt64();
        ulong parentRef = br.ReadUInt64();
        string name = br.ReadString();
        if (!IsValidDrive(drive) || name.Length > MaxNameChars) { bw.Write(87); return; }

        bool ok = false;
        long size = 0, ticks = 0;
        try { ok = MftRecordMeta.TryGet(drive, mftRef, parentRef, name, out size, out ticks); }
        catch { ok = false; }

        bw.Write(0);
        bw.Write(ok);
        bw.Write(size);
        bw.Write(ticks);
    }

    private sealed class ChunkedWriteStream(Stream inner) : Stream
    {
        private const int ChunkBytes = 1 << 16;

        public override bool CanRead => false;
        public override bool CanSeek => false;
        public override bool CanWrite => true;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() => inner.Flush();
        public override int Read(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => inner.Write(buffer, offset, count);

        public override void Write(ReadOnlySpan<byte> buffer)
        {
            while (buffer.Length > 0)
            {
                int n = Math.Min(buffer.Length, ChunkBytes);
                inner.Write(buffer[..n]);
                buffer = buffer[n..];
            }
        }
    }
}
