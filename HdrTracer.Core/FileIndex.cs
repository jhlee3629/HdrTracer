using System.Runtime.CompilerServices;
using System.Runtime.InteropServices;
using System.IO;

namespace HdrTracer.Core;

public sealed class FileIndex
{
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    public struct Entry
    {
        public int    NameOffset;
        public ushort NameLength;
        public ushort Flags;
        public int    ParentIndex;
        public long   Size;
        public long   ModifiedTicks; 
        public ulong  MftRef;
    }

    private const ushort FlagDirectory = 1;
    private const ushort FlagDeleted   = 2;
    private const ushort FlagHiddenSystem = 4;
    private const ushort FlagHiddenSystemEffective = 8;

    private const int InitialCapacity  = 1 << 18;
    private const int InitialPoolChars = 8 * 1024 * 1024;
    private const ulong MftRefMask     = 0x0000_FFFF_FFFF_FFFFUL;
    private const ulong NtfsRootMftRef = 5UL;

    private Entry[] _entries = new Entry[InitialCapacity];
    private char[]  _pool    = new char[InitialPoolChars];
    private int _count;
    private int _poolPos;

    private readonly Dictionary<ulong, int> _mftToIndex = new(InitialCapacity);
    private Dictionary<ulong, int[]>? _linkGroups;
    private ulong[] _parentRefs = new ulong[InitialCapacity];
    private ushort[] _selfSeqs = new ushort[InitialCapacity];

    private int[] _nameRank = Array.Empty<int>();
    private int _rankedCount;
    private int _renamedSinceRank;
    private int _rankBuilding;
    private List<int>? _renamedDuringRank;
    private readonly System.Threading.ManualResetEventSlim _rankDone = new(true);

    private readonly HashSet<int> _renamedSinceNgram = new();

    /// <summary>배열에 자리를 차지한 항목 수. 삭제 표시된 것도 포함한다(내부용).</summary>
    public int Count => _count;

    /// <summary>
    /// 실제로 살아 있는 항목 수. 삭제된 것은 빠진다.
    /// 사용자에게 보여줄 총계는 Count가 아니라 이 값을 써야 한다
    /// (Count는 삭제해도 줄지 않아 유령까지 세게 된다).
    /// </summary>
    public long LiveCount => FileCount + DirCount;

    public long FileCount { get; private set; }
    public long DirCount  { get; private set; }
    public long StringPoolBytes => (long)_poolPos * sizeof(char);
    public long EntryArrayBytes => (long)_count * Unsafe.SizeOf<Entry>();

    public string DriveLetter { get; set; } = "";

    /// <summary>폴더가 삭제된 적이 있어 하위 항목 정리가 필요한지.</summary>
    private bool _needOrphanPurge;
    private List<int>? _nameTouched;

    private NgramIndex? _ngram;
    private int _ngramBuiltAtCount;

    public NgramIndex? Ngram => _ngram;
    public int NgramBuiltAtCount => _ngramBuiltAtCount;

    public unsafe void Add(char* namePtr, int nameLen, ulong mftRef, ulong parentRef, bool isDir, long size, bool isHiddenSystem = false)
    {
        if (_count == _entries.Length)
        {
            Array.Resize(ref _entries, _entries.Length * 2);
            Array.Resize(ref _parentRefs, _parentRefs.Length * 2);
            Array.Resize(ref _selfSeqs, _selfSeqs.Length * 2);
        }
        EnsurePoolCapacity(nameLen);

        fixed (char* poolPtr = _pool)
        {
            Buffer.MemoryCopy(namePtr, poolPtr + _poolPos,
                (_pool.Length - _poolPos) * sizeof(char),
                nameLen * sizeof(char));
        }

        ulong selfMasked = mftRef & MftRefMask;

        ushort flags = (ushort)(isDir ? FlagDirectory : 0);
        if (isHiddenSystem) flags |= FlagHiddenSystem;

        _entries[_count] = new Entry
        {
            NameOffset  = _poolPos,
            NameLength  = (ushort)nameLen,
            Flags       = flags,
            ParentIndex = -2,
            Size        = size,
            MftRef      = selfMasked
        };
        _parentRefs[_count] = parentRef;
        _selfSeqs[_count] = (ushort)(mftRef >> 48);

        _mftToIndex.TryAdd(selfMasked, _count);
        _poolPos += nameLen;
        if (isDir) DirCount++; else FileCount++;
        _count++;
    }

    public int LinkParents()
    {
        int rootCount = 0;
        int stale = 0;
        for (int i = 0; i < _count; i++)
        {
            ulong pFull = _parentRefs[i];
            ushort pSeq = (ushort)(pFull >> 48);

            if (_mftToIndex.TryGetValue(pFull & MftRefMask, out int parentIdx) && parentIdx != i)
            {
                ushort actualSeq = _selfSeqs[parentIdx];
                if (pSeq != 0 && actualSeq != 0 && pSeq != actualSeq)
                {
                    _entries[i].ParentIndex = -1;
                    _entries[i].Flags |= FlagDeleted;
                    stale++;
                }
                else
                {
                    _entries[i].ParentIndex = parentIdx;
                }
            }
            else
            {
                _entries[i].ParentIndex = -1;
                rootCount++;
            }
        }
        _parentRefs = Array.Empty<ulong>();
        _selfSeqs = Array.Empty<ushort>();

        if (stale > 0)
        {
            _needOrphanPurge = true;
            PurgeOrphansIfNeeded();
        }

        int shadowed = RemoveShadowedDuplicates();
        if (shadowed > 0)
        {
            _needOrphanPurge = true;
            PurgeOrphansIfNeeded();
        }

        if (stale > 0 || shadowed > 0)
        {
            _mftToIndex.Clear();
            for (int i = 0; i < _count; i++)
            {
                if ((_entries[i].Flags & FlagDeleted) != 0) continue;
                _mftToIndex.TryAdd(_entries[i].MftRef, i);
            }
            RecountLive();
        }
        else
        {
            PropagateHiddenSystem();
        }

        StaleParentCount = stale;
        ShadowedDuplicateCount = shadowed;
        return rootCount;
    }

    public int StaleParentCount { get; private set; }

    public bool NameRankReady => System.Threading.Volatile.Read(ref _rankedCount) > 0;

    public bool NameRankBuilding => System.Threading.Volatile.Read(ref _rankBuilding) == 1;

    public bool WaitNameRank(int timeoutMs) => _rankDone.Wait(timeoutMs);

    public int UnrankedEstimate => Math.Max(0, _count - System.Threading.Volatile.Read(ref _rankedCount)) + _renamedSinceRank;

    public (int[] Ranks, int Count) GetNameRankSnapshot()
    {
        var ranks = _nameRank;
        int count = Math.Min(System.Threading.Volatile.Read(ref _rankedCount), ranks.Length);
        return (ranks, count);
    }

    public void BuildNameRank()
    {
        if (System.Threading.Interlocked.Exchange(ref _rankBuilding, 1) == 1) return;
        _rankDone.Reset();
        RunNameRankBuild();
    }

    public void StartNameRankBuild()
    {
        if (System.Threading.Interlocked.Exchange(ref _rankBuilding, 1) == 1) return;
        _rankDone.Reset();
        _ = System.Threading.Tasks.Task.Run(() =>
        {
            try { RunNameRankBuild(); } catch { }
        });
    }

    private void RunNameRankBuild()
    {
        try
        {
            int n, live = 0;
            char[] pool;
            int[] order, offs;
            ushort[] lens;

            lock (this)
            {
                n = _count;
                pool = _pool;
                order = new int[n];
                for (int i = 0; i < n; i++)
                    if ((_entries[i].Flags & FlagDeleted) == 0) order[live++] = i;

                offs = new int[live];
                lens = new ushort[live];
                for (int k = 0; k < live; k++)
                {
                    ref var e = ref _entries[order[k]];
                    offs[k] = e.NameOffset;
                    lens[k] = e.NameLength;
                }
                _renamedDuringRank = new List<int>();
            }

            var k0 = new ulong[live];
            var k1 = new ulong[live];
            var pos = new int[live];
            for (int k = 0; k < live; k++)
            {
                var s = pool.AsSpan(offs[k], lens[k]);
                k0[k] = NaturalName.Prefix(s, 0);
                k1[k] = NaturalName.Prefix(s, 4);
                pos[k] = k;
            }

            Comparison<int> cmp = (a, b) =>
            {
                int c = k0[a].CompareTo(k0[b]);
                if (c != 0) return c;
                c = k1[a].CompareTo(k1[b]);
                if (c != 0) return c;
                c = NaturalName.Compare(pool.AsSpan(offs[a], lens[a]), pool.AsSpan(offs[b], lens[b]));
                return c != 0 ? c : a.CompareTo(b);
            };
            pos = ParallelSort(pos, cmp);

            var ranks = new int[n];
            Array.Fill(ranks, -1);
            for (int r = 0; r < live; r++) ranks[order[pos[r]]] = r;

            lock (this)
            {
                var renamed = _renamedDuringRank!;
                foreach (int idx in renamed)
                    if ((uint)idx < (uint)n) ranks[idx] = -1;

                _nameRank = ranks;
                _renamedSinceRank = renamed.Count;
                _renamedDuringRank = null;
                System.Threading.Volatile.Write(ref _rankedCount, n);
            }
        }
        finally
        {
            if (_renamedDuringRank is not null)
                lock (this) _renamedDuringRank = null;
            System.Threading.Volatile.Write(ref _rankBuilding, 0);
            _rankDone.Set();
        }
    }

    private static int[] ParallelSort(int[] items, Comparison<int> cmp)
    {
        int n = items.Length;
        int parts = Math.Clamp(Environment.ProcessorCount - 1, 1, 16);
        if (n < 100_000 || parts == 1)
        {
            Array.Sort(items, cmp);
            return items;
        }

        var comparer = Comparer<int>.Create(cmp);
        var starts = new int[parts + 1];
        for (int p = 0; p <= parts; p++) starts[p] = (int)((long)n * p / parts);

        System.Threading.Tasks.Parallel.For(0, parts, p =>
            Array.Sort(items, starts[p], starts[p + 1] - starts[p], comparer));

        var src = items;
        var dst = new int[n];
        var runs = new List<int>(starts);
        while (runs.Count > 2)
        {
            int pairs = (runs.Count - 1) / 2;
            var next = new List<int>(pairs + 2) { 0 };
            var from = src;
            var to = dst;
            var cur = runs;
            System.Threading.Tasks.Parallel.For(0, (cur.Count - 1 + 1) / 2, q =>
            {
                int lo = cur[2 * q];
                int mid = cur[Math.Min(2 * q + 1, cur.Count - 1)];
                int hi = cur[Math.Min(2 * q + 2, cur.Count - 1)];
                int i = lo, j = mid, k = lo;
                while (i < mid && j < hi) to[k++] = cmp(from[i], from[j]) <= 0 ? from[i++] : from[j++];
                while (i < mid) to[k++] = from[i++];
                while (j < hi) to[k++] = from[j++];
            });
            for (int q = 2; q < cur.Count; q += 2) next.Add(cur[q]);
            if ((cur.Count - 1) % 2 == 1) next.Add(cur[cur.Count - 1]);
            runs = next;
            (src, dst) = (dst, src);
        }
        return src;
    }

    public int ShadowedDuplicateCount { get; private set; }

    private int RemoveShadowedDuplicates()
    {
        var seen = new Dictionary<long, int>(_count);
        List<(int First, int Second)>? pairs = null;

        for (int i = 0; i < _count; i++)
        {
            ref var e = ref _entries[i];
            if ((e.Flags & FlagDeleted) != 0) continue;
            if (e.ParentIndex < 0) continue;

            var name = _pool.AsSpan(e.NameOffset, e.NameLength);
            int h = string.GetHashCode(name, StringComparison.OrdinalIgnoreCase);
            long key = ((long)e.ParentIndex << 32) | (uint)h;

            if (seen.TryAdd(key, i)) continue;

            int j = seen[key];
            ref var f = ref _entries[j];
            if (f.MftRef == e.MftRef) continue;
            if (!name.Equals(_pool.AsSpan(f.NameOffset, f.NameLength), StringComparison.OrdinalIgnoreCase)) continue;

            (pairs ??= new List<(int, int)>()).Add((j, i));
        }

        if (pairs is null) return 0;

        int removed = 0;
        foreach (var (a, b) in pairs)
        {
            if ((_entries[a].Flags & FlagDeleted) != 0 || (_entries[b].Flags & FlagDeleted) != 0) continue;

            ulong real = QueryFileId(GetFullPath(a)) & MftRefMask;
            int drop = real != 0 && real == _entries[b].MftRef ? a : b;

            _entries[drop].Flags |= FlagDeleted;
            removed++;
        }
        return removed;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ByHandleFileInformation
    {
        public uint Attributes;
        public uint CreationLow, CreationHigh;
        public uint AccessLow, AccessHigh;
        public uint WriteLow, WriteHigh;
        public uint VolumeSerial;
        public uint SizeHigh, SizeLow;
        public uint Links;
        public uint IndexHigh, IndexLow;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern Microsoft.Win32.SafeHandles.SafeFileHandle CreateFileW(
        string name, uint access, uint share, IntPtr security, uint disposition, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool GetFileInformationByHandle(
        Microsoft.Win32.SafeHandles.SafeFileHandle handle, out ByHandleFileInformation info);

    private static ulong QueryFileId(string? path)
    {
        if (string.IsNullOrEmpty(path)) return 0;
        try
        {
            string p = path.StartsWith(@"\\?\", StringComparison.Ordinal) ? path : @"\\?\" + path;
            using var h = CreateFileW(p, 0x80, 0x7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero);
            if (h.IsInvalid) return 0;
            if (!GetFileInformationByHandle(h, out var info)) return 0;
            return ((ulong)info.IndexHigh << 32) | info.IndexLow;
        }
        catch
        {
            return 0;
        }
    }

    public void PropagateHiddenSystem()
    {
        lock (this)
        {
            var memo = new byte[_count];

            var path = new int[256];

            for (int i = 0; i < _count; i++)
            {
                if (memo[i] != 0) continue;

                int len = 0;
                int cur = i;
                byte resolved = 0; 

                while (cur >= 0)
                {
                    if (memo[cur] != 0) { resolved = memo[cur]; break; }    

                    bool isRoot = _entries[cur].ParentIndex < 0;

                    if (!isRoot && (_entries[cur].Flags & FlagHiddenSystem) != 0)  
                    {
                        memo[cur] = 1;
                        resolved = 1;
                        break;
                    }
                    if (len < path.Length) path[len] = cur;
                    len++;
                    cur = _entries[cur].ParentIndex;   
                }

                if (resolved == 0) resolved = 2;

                int fill = Math.Min(len, path.Length);
                for (int k = 0; k < fill; k++)
                    memo[path[k]] = resolved;
            }

            for (int i = 0; i < _count; i++)
            {
                // 상속이 풀린 경우(2)에는 플래그를 지운다. 지우지 않으면 숨김 폴더 밖으로
                // 옮겨진 항목이 계속 감춰진 채로 남는다.
                if (memo[i] == 1)      _entries[i].Flags |= FlagHiddenSystemEffective;
                else if (memo[i] == 2) _entries[i].Flags &= unchecked((ushort)~FlagHiddenSystemEffective);
            }
        }
    }

    public unsafe void AddAndLink(char* namePtr, int nameLen, ulong mftRef, ulong parentRef, bool isDir, long size, bool isHiddenSystem = false)
    {
        ulong key = mftRef & MftRefMask;
        if (_mftToIndex.ContainsKey(key)) return;

        if (_count == _entries.Length)
            Array.Resize(ref _entries, _entries.Length * 2);
        EnsurePoolCapacity(nameLen);

        fixed (char* poolPtr = _pool)
        {
            Buffer.MemoryCopy(namePtr, poolPtr + _poolPos,
                (_pool.Length - _poolPos) * sizeof(char),
                nameLen * sizeof(char));
        }

        ulong parentKey = parentRef & MftRefMask;
        int parentIdx = _mftToIndex.TryGetValue(parentKey, out int p) ? p : -1;

        ushort flags = (ushort)(isDir ? FlagDirectory : 0);
        if (isHiddenSystem) flags |= FlagHiddenSystem;

        bool effective = isHiddenSystem
            || (parentIdx >= 0 && (_entries[parentIdx].Flags & FlagHiddenSystemEffective) != 0);
        if (effective) flags |= FlagHiddenSystemEffective;

        _entries[_count] = new Entry
        {
            NameOffset  = _poolPos,
            NameLength  = (ushort)nameLen,
            Flags       = flags,
            ParentIndex = parentIdx,
            Size        = size,
            MftRef      = key
        };
        _mftToIndex[key] = _count;
        (_nameTouched ??= new List<int>()).Add(_count);
        _poolPos += nameLen;
        if (isDir) DirCount++; else FileCount++;
        _count++;
    }

    public void RemoveByMftRef(ulong mftRef)
    {
        ulong key = mftRef & MftRefMask;
        if (!_mftToIndex.TryGetValue(key, out int idx)) return;
        MarkDeleted(idx);
        _linkGroups ??= BuildLinkGroups();
        if (!_linkGroups.TryGetValue(key, out var group)) return;
        foreach (int o in group)
        {
            if (o == idx || (_entries[o].Flags & FlagDeleted) != 0) continue;
            _entries[o].Flags |= FlagDeleted;
            DecrementCount(false);
        }
    }

    public unsafe bool ApplyHardLinkChange(char* namePtr, int nameLen, ulong mftRef, ulong parentRef)
    {
        ulong key = mftRef & MftRefMask;
        if (!_mftToIndex.TryGetValue(key, out int primary)) return false;
        if ((_entries[primary].Flags & FlagDirectory) != 0) return false;
        if (!_mftToIndex.TryGetValue(parentRef & MftRefMask, out int parentIdx)) return false;

        var name = new ReadOnlySpan<char>(namePtr, nameLen);
        _linkGroups ??= BuildLinkGroups();
        int[] group = _linkGroups.TryGetValue(key, out var g) ? g : new[] { primary };

        int found = -1;
        foreach (int o in group)
        {
            if ((_entries[o].Flags & FlagDeleted) != 0) continue;
            if (_entries[o].ParentIndex != parentIdx) continue;
            if (!GetNameSpan(o).Equals(name, StringComparison.OrdinalIgnoreCase)) continue;
            found = o;
            break;
        }

        string? parentPath = GetFullPath(parentIdx);
        if (string.IsNullOrEmpty(parentPath)) return false;
        string path = parentPath[^1] == '\\' ? parentPath + name.ToString() : parentPath + "\\" + name.ToString();
        string probe = path.Length >= 248 ? "\\\\?\\" + path : path;
        bool exists = File.Exists(probe);

        if (exists && found < 0)
        {
            if (_count == _entries.Length)
                Array.Resize(ref _entries, _entries.Length * 2);
            EnsurePoolCapacity(nameLen);
            fixed (char* poolPtr = _pool)
            {
                Buffer.MemoryCopy(namePtr, poolPtr + _poolPos,
                    (_pool.Length - _poolPos) * sizeof(char),
                    nameLen * sizeof(char));
            }
            ushort flags = (ushort)(_entries[primary].Flags & FlagHiddenSystem);
            if ((flags & FlagHiddenSystem) != 0 || (_entries[parentIdx].Flags & FlagHiddenSystemEffective) != 0)
                flags |= FlagHiddenSystemEffective;
            _entries[_count] = new Entry
            {
                NameOffset    = _poolPos,
                NameLength    = (ushort)nameLen,
                Flags         = flags,
                ParentIndex   = parentIdx,
                Size          = _entries[primary].Size,
                ModifiedTicks = _entries[primary].ModifiedTicks,
                MftRef        = key
            };
            var grown = new int[group.Length + 1];
            group.CopyTo(grown, 0);
            grown[^1] = _count;
            _linkGroups[key] = grown;
            (_nameTouched ??= new List<int>()).Add(_count);
            _poolPos += nameLen;
            FileCount++;
            _count++;
            return true;
        }

        if (!exists && found >= 0)
        {
            int next = -1;
            foreach (int o in group)
            {
                if (o == found || (_entries[o].Flags & FlagDeleted) != 0) continue;
                next = o;
                break;
            }
            if (next < 0) return false;
            _entries[found].Flags |= FlagDeleted;
            DecrementCount(false);
            if (found == primary) _mftToIndex[key] = next;
            return true;
        }

        return false;
    }

    /// <summary>
    /// 항목을 삭제 표시하고 개수·조회표를 정리한다.
    /// 폴더였다면 하위 항목까지 정리해야 하므로 예약해 둔다
    /// (여기서 자식을 찾으면 부모→자식 색인이 없어 전수 조사가 된다).
    /// </summary>
    private void MarkDeleted(int idx)
    {
        if ((_entries[idx].Flags & FlagDeleted) != 0) return;

        _entries[idx].Flags |= FlagDeleted;

        bool isDir = (_entries[idx].Flags & FlagDirectory) != 0;
        DecrementCount(isDir);
        if (isDir) _needOrphanPurge = true;

        _mftToIndex.Remove(_entries[idx].MftRef);
    }

    /// <summary>
    /// 지워진 폴더의 하위 항목까지 삭제 표시한다.
    ///
    /// 왜 필요한가: 폴더를 지울 때 그 안의 항목마다 USN 삭제 기록이 오지 않는 경우가 있다.
    /// 그러면 부모만 사라지고 자식이 인덱스에 남아, GetFullPath가 이미 없는 부모 이름을
    /// 붙여 엉뚱한 경로(예: D:\$RKU7ETH\안쪽1.txt)를 만들어 낸다. 열리지도 않는다.
    ///
    /// 왜 검색 직전에 하는가: 부모→자식 색인이 없어 자식을 찾으려면 전수 조사가 필요하다.
    /// 삭제할 때마다 하면 속도가 무너지므로, 폴더 삭제가 있었을 때만 한 번, 전체를 한 번만 훑는다.
    /// PropagateHiddenSystem과 같은 메모 방식이라 한 번의 순회로 끝난다.
    /// </summary>
    /// <returns>실제로 정리한 항목이 있으면 true.</returns>
    public bool PurgeOrphansIfNeeded()
    {
        lock (this)
        {
            bool dupRemoved = PurgeTouchedDuplicates();
            if (!_needOrphanPurge) return dupRemoved;
            _needOrphanPurge = false;
            if (_count == 0) return dupRemoved;

            // 0 = 미확인, 1 = 삭제됨(자신 또는 조상), 2 = 살아 있음
            var memo = new byte[_count];
            for (int i = 0; i < _count; i++)
                if ((_entries[i].Flags & FlagDeleted) != 0) memo[i] = 1;

            var path = new int[256];
            int purged = 0;

            for (int i = 0; i < _count; i++)
            {
                if (memo[i] != 0) continue;

                int len = 0;
                int cur = i;
                byte resolved = 0;

                while (cur >= 0)
                {
                    if (memo[cur] != 0) { resolved = memo[cur]; break; }
                    if (len < path.Length) path[len] = cur;
                    len++;

                    int next = _entries[cur].ParentIndex;
                    if (next == cur) break;      // 자기 자신을 부모로 가리키는 손상 방지
                    cur = next;
                }

                if (resolved == 0) resolved = 2;

                int fill = Math.Min(len, path.Length);
                for (int k = 0; k < fill; k++)
                {
                    int idx = path[k];
                    memo[idx] = resolved;

                    if (resolved != 1) continue;
                    if ((_entries[idx].Flags & FlagDeleted) != 0) continue;

                    _entries[idx].Flags |= FlagDeleted;
                    DecrementCount((_entries[idx].Flags & FlagDirectory) != 0);
                    _mftToIndex.Remove(_entries[idx].MftRef);
                    purged++;
                }
            }

            // 폴더가 지워지거나 옮겨졌으므로 숨김+시스템 상속도 다시 계산한다.
            // (휴지통으로 옮겨진 항목이 그 안에서 감춰지는 것이 이 계산의 효과다)
            PropagateHiddenSystem();

            return purged > 0 || dupRemoved;
        }
    }

    private bool PurgeTouchedDuplicates()
    {
        var touched = _nameTouched;
        if (touched is null || touched.Count == 0) return false;
        _nameTouched = null;

        var byParent = new Dictionary<int, List<int>>();
        foreach (int t in touched)
        {
            if ((uint)t >= (uint)_count) continue;
            ref var e = ref _entries[t];
            if ((e.Flags & FlagDeleted) != 0 || e.ParentIndex < 0) continue;
            if (!byParent.TryGetValue(e.ParentIndex, out var list))
                byParent[e.ParentIndex] = list = new List<int>(1);
            if (!list.Contains(t)) list.Add(t);
        }
        if (byParent.Count == 0) return false;

        List<(int A, int B)>? pairs = null;
        for (int i = 0; i < _count; i++)
        {
            ref var e = ref _entries[i];
            if ((e.Flags & FlagDeleted) != 0) continue;
            if (!byParent.TryGetValue(e.ParentIndex, out var list)) continue;
            var name = _pool.AsSpan(e.NameOffset, e.NameLength);
            foreach (int t in list)
            {
                if (t == i) continue;
                ref var f = ref _entries[t];
                if (!name.Equals(_pool.AsSpan(f.NameOffset, f.NameLength), StringComparison.OrdinalIgnoreCase)) continue;
                if (t < i && list.Contains(i)) continue;
                (pairs ??= new List<(int, int)>()).Add((t, i));
            }
        }
        if (pairs is null) return false;

        int removed = 0;
        foreach (var (a, b) in pairs)
        {
            if ((_entries[a].Flags & FlagDeleted) != 0 || (_entries[b].Flags & FlagDeleted) != 0) continue;
            ulong real = QueryFileId(GetFullPath(a)) & MftRefMask;
            if (real == 0) continue;
            if (real == _entries[a].MftRef) { MarkDeleted(b); removed++; }
            else if (real == _entries[b].MftRef) { MarkDeleted(a); removed++; }
            else { MarkDeleted(a); MarkDeleted(b); removed += 2; }
        }
        return removed > 0;
    }

    /// <summary>
    /// 이름 바꾸기·이동을 반영한다.
    ///
    /// 부모까지 갱신해야 하는 이유: Windows에서 "휴지통으로 삭제"는 삭제가 아니라
    /// $RECYCLE.BIN 으로의 이동이며, USN에는 삭제가 아닌 RENAME_NEW_NAME으로 기록된다.
    /// 이름만 바꾸고 부모를 그대로 두면 항목이 옛 위치에 살아 있는 것처럼 남아,
    /// D:\$RKKYQWI\... 같은 실재하지 않는 경로가 만들어지고 열리지도 않는다.
    /// 일반적인 파일 이동에서도 같은 문제가 생긴다.
    /// </summary>
    /// <param name="parentRef">새 부모의 MFT 참조. 0이면 부모를 건드리지 않는다.</param>
    public unsafe void RenameByMftRef(ulong mftRef, char* namePtr, int nameLen, ulong parentRef)
    {
        ulong key = mftRef & MftRefMask;
        if (!_mftToIndex.TryGetValue(key, out int idx)) return;

        bool nameChanged = !GetNameSpan(idx).SequenceEqual(new ReadOnlySpan<char>(namePtr, nameLen));

        EnsurePoolCapacity(nameLen);

        fixed (char* poolPtr = _pool)
        {
            Buffer.MemoryCopy(namePtr, poolPtr + _poolPos,
                (_pool.Length - _poolPos) * sizeof(char),
                nameLen * sizeof(char));
        }

        _entries[idx].NameOffset = _poolPos;
        _entries[idx].NameLength = (ushort)nameLen;
        _poolPos += nameLen;
        (_nameTouched ??= new List<int>()).Add(idx);

        if (nameChanged && idx < _ngramBuiltAtCount) _renamedSinceNgram.Add(idx);

        var ranks = _nameRank;
        if ((uint)idx < (uint)ranks.Length && ranks[idx] >= 0)
        {
            ranks[idx] = -1;
            _renamedSinceRank++;
        }
        _renamedDuringRank?.Add(idx);

        // ── 부모(위치) 갱신 ──
        ulong parentKey = parentRef & MftRefMask;
        if (parentKey == 0) return;                          // 부모 정보 없음 → 이름만
        if (_entries[idx].MftRef == NtfsRootMftRef) return;  // 루트는 부모를 두지 않는다

        if (!_mftToIndex.TryGetValue(parentKey, out int parentIdx))
        {
            // 새 부모가 인덱스에 없다. 어디로 갔는지 알 수 없으므로
            // 틀린 경로를 보여주느니 없는 것으로 다룬다.
            MarkDeleted(idx);
            return;
        }
        if (parentIdx == idx) return;                        // 자기 자신 방지

        bool wasDir = (_entries[idx].Flags & FlagDirectory) != 0;
        bool moved  = _entries[idx].ParentIndex != parentIdx;

        _entries[idx].ParentIndex = parentIdx;

        // 부모가 바뀌었으니 숨김+시스템 상속을 다시 본다
        bool effective = (_entries[idx].Flags & FlagHiddenSystem) != 0
                      || (_entries[parentIdx].Flags & FlagHiddenSystemEffective) != 0;
        if (effective) _entries[idx].Flags |= FlagHiddenSystemEffective;
        else           _entries[idx].Flags &= unchecked((ushort)~FlagHiddenSystemEffective);

        // 폴더가 옮겨졌으면 그 안의 항목도 상속을 다시 계산해야 한다
        if (wasDir && moved) _needOrphanPurge = true;
    }

    private void EnsurePoolCapacity(int additionalChars)
    {
        if (_poolPos + additionalChars > _pool.Length)
        {
            int newSize = _pool.Length;
            while (_poolPos + additionalChars > newSize) newSize *= 2;
            Array.Resize(ref _pool, newSize);
        }
    }

    /// <summary>
    /// 삭제되지 않은 항목을 실제로 세어 FileCount/DirCount를 다시 맞춘다.
    /// 항목 수에 비례하는 한 번의 순회라 50만 건에서도 수 밀리초다.
    /// </summary>
    public void RecountLive()
    {
        lock (this)
        {
            long files = 0, dirs = 0;
            for (int i = 0; i < _count; i++)
            {
                if ((_entries[i].Flags & FlagDeleted) != 0) continue;
                if ((_entries[i].Flags & FlagDirectory) != 0) dirs++; else files++;
            }
            FileCount = files;
            DirCount  = dirs;
        }
    }

    /// <summary>
    /// 개수가 상식적인 범위인지. 음수이거나 전체 항목 수를 넘으면 어딘가에서 어긋난 것이다.
    /// (살아 있는 항목은 배열에 든 항목보다 많을 수 없다)
    /// </summary>
    private bool CountsLookSane()
        => FileCount >= 0 && DirCount >= 0 && FileCount + DirCount <= _count;

    /// <summary>
    /// 개수를 하나 줄인다. 0 아래로는 내려가지 않는다.
    /// 어딘가에서 중복 차감이 나더라도 총계가 음수가 되어 화면에 터무니없는 수가
    /// 표시되는 일은 막는다(한 번 음수가 되면 캐시에 저장되어 계속 이어진다).
    /// </summary>
    private void DecrementCount(bool isDir)
    {
        if (isDir) { if (DirCount  > 0) DirCount--; }
        else       { if (FileCount > 0) FileCount--; }
    }

    public bool IsDirectory(int index) => (_entries[index].Flags & FlagDirectory) != 0;
    public bool IsDeleted(int index)   => (_entries[index].Flags & FlagDeleted) != 0;
    internal ulong MftRefAt(int index) => _entries[index].MftRef;
    internal ulong ParentRefAt(int index) { int p = _entries[index].ParentIndex; return (uint)p < (uint)_count ? _entries[p].MftRef : ulong.MaxValue; }

    public bool IsHiddenSystemEffective(int index)
    {
        if ((uint)index >= (uint)_count) return false;
        return (_entries[index].Flags & FlagHiddenSystemEffective) != 0;
    }

    public bool ApplyHiddenSystem(ulong mftRef, bool isHiddenSystem)
    {
        lock (this)
        {
            if (!_mftToIndex.TryGetValue(mftRef & MftRefMask, out int idx)) return false;
            int parentIdx = _entries[idx].ParentIndex;
            if (parentIdx < 0) return false;
            bool had = (_entries[idx].Flags & FlagHiddenSystem) != 0;
            if (had == isHiddenSystem) return false;

            if (isHiddenSystem) _entries[idx].Flags |= FlagHiddenSystem;
            else                _entries[idx].Flags &= unchecked((ushort)~FlagHiddenSystem);

            bool effective = isHiddenSystem || (_entries[parentIdx].Flags & FlagHiddenSystemEffective) != 0;
            if (effective) _entries[idx].Flags |= FlagHiddenSystemEffective;
            else           _entries[idx].Flags &= unchecked((ushort)~FlagHiddenSystemEffective);

            if ((_entries[idx].Flags & FlagDirectory) != 0) _needOrphanPurge = true;
            return true;
        }
    }

    public int GetParentIndex(int index)
    {
        if ((uint)index >= (uint)_count) return -1;
        return _entries[index].ParentIndex;
    }

    public void RefreshMetadataByMftRef(ulong mftRef)
    {
        lock (this)
        {
            if (!_mftToIndex.TryGetValue(mftRef & MftRefMask, out int idx)) return;
            if (!TryReadMetadata(idx, mftRef, out long size, out long ticks)) return;
            ApplyMetadataToLinks(idx, size, ticks);
        }
    }

    private void ApplyMetadataToLinks(int idx, long size, long ticks)
    {
        bool isDir = (_entries[idx].Flags & FlagDirectory) != 0;
        _entries[idx].Size = isDir ? 0 : size;
        _entries[idx].ModifiedTicks = ticks;
        if (isDir) return;
        _linkGroups ??= BuildLinkGroups();
        if (!_linkGroups.TryGetValue(_entries[idx].MftRef, out var group)) return;
        foreach (int o in group)
        {
            if (o == idx || (_entries[o].Flags & FlagDeleted) != 0) continue;
            _entries[o].Size = size;
            _entries[o].ModifiedTicks = ticks;
        }
    }

    private Dictionary<ulong, int[]> BuildLinkGroups()
    {
        var tmp = new Dictionary<ulong, List<int>>();
        for (int i = 0; i < _count; i++)
        {
            if ((_entries[i].Flags & (FlagDeleted | FlagDirectory)) != 0) continue;
            ulong key = _entries[i].MftRef;
            if (!_mftToIndex.TryGetValue(key, out int primary) || primary == i) continue;
            if (!tmp.TryGetValue(key, out var list))
            {
                list = new List<int> { primary };
                tmp[key] = list;
            }
            list.Add(i);
        }
        var groups = new Dictionary<ulong, int[]>(tmp.Count);
        foreach (var (key, list) in tmp) groups[key] = list.ToArray();
        return groups;
    }

    private bool TryReadMetadata(int idx, ulong mftRef, out long size, out long ticks)
    {
        size = 0;
        ticks = 0;
        string? path = GetFullPath(idx);
        if (string.IsNullOrEmpty(path)) return false;
        var info = FileInfoFetcher.Get(path);
        if (info.Found)
        {
            size = info.Size;
            ticks = info.ModifiedUtc.Ticks;
            return true;
        }
        int p = _entries[idx].ParentIndex;
        ulong parentRef = (uint)p < (uint)_count ? _entries[p].MftRef : ulong.MaxValue;
        return HelperLink.Active
            ? HelperLink.RecordMeta(DriveLetter, mftRef, parentRef, GetNameSpan(idx), out size, out ticks)
            : MftRecordMeta.TryGet(DriveLetter, mftRef, parentRef, GetNameSpan(idx), out size, out ticks);
    }

    public void EnsureMetadata(int index)
    {
        if ((uint)index >= (uint)_count || _entries[index].ModifiedTicks != 0) return;
        lock (this)
        {
            if (_entries[index].ModifiedTicks != 0) return;
            if (!TryReadMetadata(index, _entries[index].MftRef, out long size, out long ticks)) return;
            ApplyMetadataToLinks(index, size, ticks);
        }
    }

    public void SetMetadata(int index, long size, DateTime modifiedUtc)
    {
        if ((uint)index >= (uint)_count) return;
        _entries[index].Size = size;
        _entries[index].ModifiedTicks = modifiedUtc.Ticks;
    }

    public long GetSize(int index)
    {
        if ((uint)index >= (uint)_count) return 0;
        return _entries[index].Size;
    }

    public DateTime GetModifiedUtc(int index)
    {
        if ((uint)index >= (uint)_count) return DateTime.MinValue;
        long ticks = _entries[index].ModifiedTicks;
        if (ticks == 0) return DateTime.MinValue;
        return new DateTime(ticks, DateTimeKind.Utc);
    }

    public bool HasMetadata(int index)
    {
        if ((uint)index >= (uint)_count) return false;
        return _entries[index].ModifiedTicks != 0;
    }

    public string GetName(int index)
    {
        ref var e = ref _entries[index];
        return new string(_pool, e.NameOffset, e.NameLength);
    }

    public ReadOnlySpan<char> GetNameSpan(int index)
    {
        ref var e = ref _entries[index];
        return _pool.AsSpan(e.NameOffset, e.NameLength);
    }

    public string? GetFullPath(int index)
    {
        if ((uint)index >= (uint)_count) return null;

        Span<int> stack = stackalloc int[64];
        int depth = 0;
        int cur = index;

        while (cur >= 0 && depth < stack.Length)
        {
            if (_entries[cur].MftRef == NtfsRootMftRef) break;
            stack[depth++] = cur;
            cur = _entries[cur].ParentIndex;
        }

        int totalLen = DriveLetter.Length + 1;
        for (int i = 0; i < depth; i++)
        {
            totalLen += _entries[stack[i]].NameLength;
            if (i > 0) totalLen += 1;
        }

        return string.Create(totalLen, (this, stack: stack.ToArray(), depth, drive: DriveLetter), static (span, state) =>
        {
            int pos = 0;
            state.drive.AsSpan().CopyTo(span);
            pos += state.drive.Length;
            span[pos++] = '\\';

            for (int i = state.depth - 1; i >= 0; i--)
            {
                ref var e = ref state.Item1._entries[state.stack[i]];
                state.Item1._pool.AsSpan(e.NameOffset, e.NameLength).CopyTo(span.Slice(pos));
                pos += e.NameLength;
                if (i > 0) span[pos++] = '\\';
            }
        });
    }

    public void WriteTo(BinaryWriter bw)
    {
        lock (this)
        {
            // 어긋난 값을 캐시에 남기지 않는다. 한 번 잘못 저장되면
            // 다음 실행마다 그 값을 다시 읽어 계속 이어진다.
            if (!CountsLookSane()) RecountLive();
            if (_needOrphanPurge) PurgeOrphansIfNeeded();

            bw.Write(_count);
            bw.Write(_poolPos);

            int entryBytes = _count * Unsafe.SizeOf<Entry>();
            var span = MemoryMarshal.AsBytes(_entries.AsSpan(0, _count));
            bw.Write(span);

            var charBytes = MemoryMarshal.AsBytes(_pool.AsSpan(0, _poolPos));
            bw.Write(charBytes);

            bw.Write(FileCount);
            bw.Write(DirCount);
        }
    }

    public static FileIndex ReadFrom(BinaryReader br)
    {
        int count = br.ReadInt32();
        int poolPos = br.ReadInt32();

        var index = new FileIndex();

        if (count > index._entries.Length)
            index._entries = new Entry[count];
        int entryBytes = count * Unsafe.SizeOf<Entry>();
        var entrySpan = MemoryMarshal.AsBytes(index._entries.AsSpan(0, count));
        int read = br.Read(entrySpan);
        if (read != entryBytes) throw new InvalidDataException("Entry data truncated");

        if (poolPos > index._pool.Length)
            index._pool = new char[poolPos];
        var poolSpan = MemoryMarshal.AsBytes(index._pool.AsSpan(0, poolPos));
        read = br.Read(poolSpan);
        if (read != poolPos * 2) throw new InvalidDataException("Pool data truncated");

        index._count = count;
        index._poolPos = poolPos;

        index.FileCount = br.ReadInt64();
        index.DirCount  = br.ReadInt64();

        // 저장된 값을 그대로 믿지 않고 실제 항목으로 다시 센다.
        // 이렇게 해야 이미 잘못 저장된 캐시를 가진 사용자도 다음 실행에서 저절로 정상이 된다
        // (캐시를 직접 지우라고 안내할 방법이 없다). 50만 건에서 수 밀리초.
        index.RecountLive();

        index._mftToIndex.EnsureCapacity(count);
        for (int i = 0; i < count; i++)
        {
            if ((index._entries[i].Flags & FlagDeleted) != 0) continue;
            index._mftToIndex.TryAdd(index._entries[i].MftRef, i);
        }

        index._parentRefs = Array.Empty<ulong>();
        index._selfSeqs = Array.Empty<ushort>();

        return index;
    }

    public void BuildNgramIndex()
    {
        var ng = new NgramIndex();
        ng.BuildFromIndex(this);
        _ngram = ng;
        _ngramBuiltAtCount = _count;
        _renamedSinceNgram.Clear();
    }

    public int[] GetRenamedSinceNgram()
    {
        lock (this)
        {
            if (_renamedSinceNgram.Count == 0) return Array.Empty<int>();
            var arr = new int[_renamedSinceNgram.Count];
            _renamedSinceNgram.CopyTo(arr);
            return arr;
        }
    }

    public void RestoreRenamedSinceNgram(int[] entries)
    {
        lock (this)
        {
            foreach (int i in entries)
                if ((uint)i < (uint)_count && i < _ngramBuiltAtCount) _renamedSinceNgram.Add(i);
        }
    }

    public void SetNgramIndex(NgramIndex ngram, int builtAtCount)
    {
        _ngram = ngram;
        _ngramBuiltAtCount = builtAtCount;
    }

    public void ClearNgramIndex()
    {
        _ngram = null;
        _ngramBuiltAtCount = 0;
        _renamedSinceNgram.Clear();
    }
}