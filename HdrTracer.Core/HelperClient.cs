using System.IO;
using System.IO.Pipes;
using System.Text;

namespace HdrTracer.Core;

public sealed record HelperJournalInfo(ulong JournalId, long FirstUsn, long NextUsn, long LowestValidUsn, long MaxUsn);

public sealed class HelperClient : IDisposable
{
    private readonly NamedPipeClientStream _pipe;
    private readonly BufferedStream _out;
    private readonly BinaryReader _br;
    private readonly BinaryWriter _bw;
    private readonly object _lock = new();

    private HelperClient(NamedPipeClientStream pipe)
    {
        _pipe = pipe;
        _out = new BufferedStream(pipe, 1 << 12);
        _br = new BinaryReader(new FullReadStream(pipe), Encoding.UTF8, true);
        _bw = new BinaryWriter(_out, Encoding.UTF8, true);
    }

    public static HelperClient? TryConnect(int timeoutMs)
    {
        var pipe = new NamedPipeClientStream(".", HelperServer.PipeName, PipeDirection.InOut, PipeOptions.None);
        try
        {
            pipe.Connect(timeoutMs);
            return new HelperClient(pipe);
        }
        catch
        {
            pipe.Dispose();
            return null;
        }
    }

    private void Send()
    {
        _bw.Flush();
        _out.Flush();
    }

    private static Exception Fail(int status)
        => status == 5 ? new UnauthorizedAccessException() : new System.ComponentModel.Win32Exception(status);

    public int Ping()
    {
        lock (_lock)
        {
            _bw.Write(HelperServer.OpPing);
            Send();
            int status = _br.ReadInt32();
            if (status != 0) throw Fail(status);
            return _br.ReadInt32();
        }
    }

    public (FileIndex Index, ulong JournalId, long StartUsn) BuildIndex(string drive)
    {
        lock (_lock)
        {
            _bw.Write(HelperServer.OpBuildIndex);
            _bw.Write(drive);
            Send();
            int status = _br.ReadInt32();
            if (status != 0) throw Fail(status);
            ulong journalId = _br.ReadUInt64();
            long startUsn = _br.ReadInt64();
            var index = FileIndex.ReadFrom(_br);
            index.DriveLetter = drive;
            return (index, journalId, startUsn);
        }
    }

    public HelperJournalInfo QueryJournal(string drive)
    {
        lock (_lock)
        {
            _bw.Write(HelperServer.OpQueryJournal);
            _bw.Write(drive);
            Send();
            int status = _br.ReadInt32();
            if (status != 0) throw Fail(status);
            return new HelperJournalInfo(_br.ReadUInt64(), _br.ReadInt64(), _br.ReadInt64(), _br.ReadInt64(), _br.ReadInt64());
        }
    }

    public int ReadJournal(string drive, ulong journalId, long startUsn, uint reasonMask, bool onlyOnClose, byte[] buffer, out int bytes)
    {
        lock (_lock)
        {
            bytes = 0;
            _bw.Write(HelperServer.OpReadJournal);
            _bw.Write(drive);
            _bw.Write(journalId);
            _bw.Write(startUsn);
            _bw.Write(reasonMask);
            _bw.Write(onlyOnClose ? 1u : 0u);
            _bw.Write(Math.Min(buffer.Length, HelperServer.MaxJournalBytes));
            Send();
            int status = _br.ReadInt32();
            if (status != 0) return status;
            int n = _br.ReadInt32();
            if (n < 0 || n > buffer.Length) throw new InvalidDataException("journal size");
            int got = 0;
            while (got < n)
            {
                int r = _br.Read(buffer, got, n - got);
                if (r <= 0) throw new EndOfStreamException();
                got += r;
            }
            bytes = n;
            return 0;
        }
    }

    public bool RecordMeta(string drive, ulong mftRef, ulong parentRef, ReadOnlySpan<char> name, out long size, out long ticks)
    {
        lock (_lock)
        {
            size = 0;
            ticks = 0;
            _bw.Write(HelperServer.OpRecordMeta);
            _bw.Write(drive);
            _bw.Write(mftRef);
            _bw.Write(parentRef);
            _bw.Write(name.ToString());
            Send();
            int status = _br.ReadInt32();
            if (status != 0) return false;
            bool ok = _br.ReadBoolean();
            size = _br.ReadInt64();
            ticks = _br.ReadInt64();
            return ok;
        }
    }

    private sealed class FullReadStream : Stream
    {
        private readonly Stream _inner;
        public FullReadStream(Stream inner) => _inner = inner;
        public override bool CanRead => true;
        public override bool CanSeek => false;
        public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException();
        public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { }
        public override long Seek(long offset, SeekOrigin origin) => throw new NotSupportedException();
        public override void SetLength(long value) => throw new NotSupportedException();
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();
        public override int Read(byte[] buffer, int offset, int count) => Read(buffer.AsSpan(offset, count));

        public override int Read(Span<byte> buffer)
        {
            int got = 0;
            while (got < buffer.Length)
            {
                int r = _inner.Read(buffer[got..]);
                if (r <= 0) break;
                got += r;
            }
            return got;
        }
    }

    public void Dispose()
    {
        try { _bw.Dispose(); } catch { }
        try { _br.Dispose(); } catch { }
        try { _out.Dispose(); } catch { }
        try { _pipe.Dispose(); } catch { }
    }
}
