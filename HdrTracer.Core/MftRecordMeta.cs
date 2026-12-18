using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace HdrTracer.Core;

public static class MftRecordMeta
{
    private const uint FSCTL_GET_NTFS_FILE_RECORD = 0x00090068;
    private const uint GENERIC_READ = 0x80000000;
    private const uint FILE_SHARE_READ = 0x1;
    private const uint FILE_SHARE_WRITE = 0x2;
    private const uint OPEN_EXISTING = 3;
    private const ulong RefMask = 0x0000_FFFF_FFFF_FFFFUL;
    private const int HeaderSize = 12;

    [DllImport("kernel32.dll", EntryPoint = "CreateFileW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern SafeFileHandle CreateFile(string name, uint access, uint share, IntPtr sa, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern unsafe bool DeviceIoControl(SafeFileHandle handle, uint code, void* inBuf, int inSize, void* outBuf, int outSize, out int returned, IntPtr overlapped);

    public static bool TryGet(string driveLetter, ulong mftRef, ulong parentRef, ReadOnlySpan<char> name, out long size, out long modifiedTicks)
    {
        size = 0;
        modifiedTicks = 0;
        if (string.IsNullOrEmpty(driveLetter)) return false;

        using var handle = CreateFile($@"\\.\{driveLetter}", GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE, IntPtr.Zero, OPEN_EXISTING, 0, IntPtr.Zero);
        if (handle.IsInvalid) return false;

        var buf = new byte[HeaderSize + 4096];
        if (!ReadRecord(handle, mftRef, buf, out int len)) return false;

        ushort flags = BitConverter.ToUInt16(buf, HeaderSize + 0x16);
        bool isDir = (flags & 0x02) != 0;
        if (BitConverter.ToUInt64(buf, HeaderSize + 0x20) != 0) return false;
        if (!MatchesName(buf, len, parentRef, name, out bool anyName)) return false;

        long ticks = 0;
        bool sizeFound = isDir;
        bool hasAttrList = false;
        int attrListPos = -1;

        int end = HeaderSize + len;
        int pos = HeaderSize + BitConverter.ToUInt16(buf, HeaderSize + 0x14);
        while (pos + 8 <= end)
        {
            uint type = BitConverter.ToUInt32(buf, pos);
            if (type == 0xFFFFFFFF) break;
            int alen = (int)BitConverter.ToUInt32(buf, pos + 4);
            if (alen <= 0 || pos + alen > end) break;

            if (type == 0x10 && buf[pos + 8] == 0)
            {
                int c = pos + BitConverter.ToUInt16(buf, pos + 0x14);
                if (c + 0x10 <= end)
                {
                    long ft = BitConverter.ToInt64(buf, c + 0x08);
                    if (ft > 0) { try { ticks = DateTime.FromFileTimeUtc(ft).Ticks; } catch { } }
                }
            }
            else if (type == 0x20)
            {
                hasAttrList = true;
                if (buf[pos + 8] == 0) attrListPos = pos;
            }
            else if (!sizeFound && type == 0x80 && buf[pos + 9] == 0 && TryDataSize(buf, pos, out long s))
            {
                size = s;
                sizeFound = true;
            }
            pos += alen;
        }

        if (!sizeFound && hasAttrList)
        {
            if (attrListPos < 0) return false;
            if (!TrySizeFromAttrList(handle, buf, attrListPos, end, mftRef & RefMask, out size)) return false;
            sizeFound = true;
        }

        if (ticks == 0 || !sizeFound) return false;
        if (!anyName && !hasAttrList) return false;
        modifiedTicks = ticks;
        return true;
    }

    private static unsafe bool ReadRecord(SafeFileHandle handle, ulong mftRef, byte[] buf, out int len)
    {
        len = 0;
        long input = (long)(mftRef & RefMask);
        int returned;
        bool ok;
        fixed (byte* p = buf)
            ok = DeviceIoControl(handle, FSCTL_GET_NTFS_FILE_RECORD, &input, sizeof(long), p, buf.Length, out returned, IntPtr.Zero);
        if (!ok || returned < HeaderSize + 0x30) return false;

        if (((ulong)BitConverter.ToInt64(buf, 0) & RefMask) != (mftRef & RefMask)) return false;
        len = (int)BitConverter.ToUInt32(buf, 8);
        if (len < 0x30 || HeaderSize + len > returned) return false;
        if (buf[HeaderSize] != 'F' || buf[HeaderSize + 1] != 'I' || buf[HeaderSize + 2] != 'L' || buf[HeaderSize + 3] != 'E') return false;
        if ((BitConverter.ToUInt16(buf, HeaderSize + 0x16) & 0x01) == 0) return false;

        ushort seq = (ushort)(mftRef >> 48);
        if (seq != 0 && BitConverter.ToUInt16(buf, HeaderSize + 0x10) != seq) return false;

        ApplyFixup(buf, HeaderSize, len);
        return true;
    }

    private static void ApplyFixup(byte[] buf, int start, int len)
    {
        int usaOffset = BitConverter.ToUInt16(buf, start + 0x04);
        int usaCount = BitConverter.ToUInt16(buf, start + 0x06);
        if (usaCount < 2 || usaOffset + usaCount * 2 > len) return;
        ushort usn = BitConverter.ToUInt16(buf, start + usaOffset);
        for (int i = 1; i < usaCount; i++)
        {
            int tail = start + i * 512 - 2;
            if (tail + 2 > start + len) break;
            if (BitConverter.ToUInt16(buf, tail) != usn) continue;
            buf[tail] = buf[start + usaOffset + i * 2];
            buf[tail + 1] = buf[start + usaOffset + i * 2 + 1];
        }
    }

    private static bool TryDataSize(byte[] buf, int pos, out long size)
    {
        size = 0;
        if (buf[pos + 8] == 0)
        {
            size = BitConverter.ToUInt32(buf, pos + 0x10);
            return true;
        }
        if (BitConverter.ToInt64(buf, pos + 0x10) != 0) return false;
        size = BitConverter.ToInt64(buf, pos + 0x30);
        return true;
    }

    private static bool MatchesName(byte[] buf, int len, ulong parentRef, ReadOnlySpan<char> name, out bool anyName)
    {
        anyName = false;
        int end = HeaderSize + len;
        int pos = HeaderSize + BitConverter.ToUInt16(buf, HeaderSize + 0x14);
        while (pos + 8 <= end)
        {
            uint type = BitConverter.ToUInt32(buf, pos);
            if (type == 0xFFFFFFFF) break;
            int alen = (int)BitConverter.ToUInt32(buf, pos + 4);
            if (alen <= 0 || pos + alen > end) break;
            if (type == 0x30 && buf[pos + 8] == 0)
            {
                int c = pos + BitConverter.ToUInt16(buf, pos + 0x14);
                if (c + 0x42 <= end)
                {
                    anyName = true;
                    int nlen = buf[c + 0x40];
                    if (c + 0x42 + nlen * 2 <= end)
                    {
                        ulong parent = BitConverter.ToUInt64(buf, c) & RefMask;
                        ReadOnlySpan<char> fname = MemoryMarshal.Cast<byte, char>(new ReadOnlySpan<byte>(buf, c + 0x42, nlen * 2));
                        bool parentOk = parentRef == ulong.MaxValue || parent == (parentRef & RefMask);
                        if (parentOk && MemoryExtensions.Equals(fname, name, StringComparison.OrdinalIgnoreCase)) return true;
                    }
                }
            }
            pos += alen;
        }
        return !anyName;
    }

    private static bool TrySizeFromAttrList(SafeFileHandle handle, byte[] buf, int attrPos, int end, ulong baseRef, out long size)
    {
        size = 0;
        int c = attrPos + BitConverter.ToUInt16(buf, attrPos + 0x14);
        int cEnd = Math.Min(c + (int)BitConverter.ToUInt32(buf, attrPos + 0x10), end);
        while (c + 0x1A <= cEnd)
        {
            uint type = BitConverter.ToUInt32(buf, c);
            if (type == 0xFFFFFFFF || type == 0) break;
            int elen = BitConverter.ToUInt16(buf, c + 4);
            if (elen <= 0) break;
            if (type == 0x80 && buf[c + 6] == 0 && BitConverter.ToInt64(buf, c + 0x08) == 0)
            {
                ulong segRef = BitConverter.ToUInt64(buf, c + 0x10);
                if ((segRef & RefMask) == baseRef) return false;
                var ext = new byte[buf.Length];
                if (!ReadRecord(handle, segRef, ext, out int elenRec)) return false;
                if ((BitConverter.ToUInt64(ext, HeaderSize + 0x20) & RefMask) != baseRef) return false;
                int eEnd = HeaderSize + elenRec;
                int p = HeaderSize + BitConverter.ToUInt16(ext, HeaderSize + 0x14);
                while (p + 8 <= eEnd)
                {
                    uint t = BitConverter.ToUInt32(ext, p);
                    if (t == 0xFFFFFFFF) break;
                    int alen = (int)BitConverter.ToUInt32(ext, p + 4);
                    if (alen <= 0 || p + alen > eEnd) break;
                    if (t == 0x80 && ext[p + 9] == 0 && TryDataSize(ext, p, out size)) return true;
                    p += alen;
                }
                return false;
            }
            c += elen;
        }
        return false;
    }
}
