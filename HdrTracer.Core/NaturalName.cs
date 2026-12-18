namespace HdrTracer.Core;

public static class NaturalName
{
    public static int Compare(ReadOnlySpan<char> a, ReadOnlySpan<char> b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            char ca = a[i], cb = b[j];
            if (ca == cb && !IsDigit(ca))
            {
                i++;
                j++;
                continue;
            }
            if (IsIgnored(ca)) { i++; continue; }
            if (IsIgnored(cb)) { j++; continue; }
            if (IsDigit(ca) && IsDigit(cb))
            {
                int si = i, sj = j;
                while (i < a.Length && a[i] == '0') i++;
                while (j < b.Length && b[j] == '0') j++;
                int ni = i, nj = j;
                while (i < a.Length && IsDigit(a[i])) i++;
                while (j < b.Length && IsDigit(b[j])) j++;
                int la = i - ni, lb = j - nj;
                if (la != lb) return la < lb ? -1 : 1;
                int c = a.Slice(ni, la).SequenceCompareTo(b.Slice(nj, lb));
                if (c != 0) return c < 0 ? -1 : 1;
                int za = ni - si, zb = nj - sj;
                if (za != zb) return za > zb ? -1 : 1;
                continue;
            }
            int ka = Class(ca), kb = Class(cb);
            if (ka != kb) return ka < kb ? -1 : 1;
            if (ka == 0)
            {
                int ra = SymbolRank(ca), rb = SymbolRank(cb);
                if (ra != rb) return ra < rb ? -1 : 1;
            }
            else
            {
                char ua = char.ToUpperInvariant(ca), ub = char.ToUpperInvariant(cb);
                if (ua != ub) return ua < ub ? -1 : 1;
            }
            i++;
            j++;
        }
        while (i < a.Length && IsIgnored(a[i])) i++;
        while (j < b.Length && IsIgnored(b[j])) j++;
        bool ea = i >= a.Length, eb = j >= b.Length;
        return ea == eb ? 0 : (ea ? -1 : 1);
    }

    public static ulong Prefix(ReadOnlySpan<char> s, int start)
    {
        ulong k = 0;
        bool stop = false;
        int end = start + 4;
        int p = 0, q = 0;
        while (p < end)
        {
            while (!stop && q < s.Length && IsIgnored(s[q])) q++;
            char c;
            if (stop || q >= s.Length) c = '\0';
            else if (IsDigit(s[q])) { c = '0'; stop = true; }
            else if (Class(s[q]) == 0)
            {
                int w = s[q] < 0x80 ? Symbols.IndexOf(s[q]) : -1;
                if (w >= 0) c = (char)(w + 2);
                else { c = s[q] < 0x20 ? '\u0001' : (char)(Symbols.Length + 2); stop = true; }
            }
            else c = char.ToUpperInvariant(s[q]);
            if (p >= start) k = (k << 16) | c;
            p++;
            q++;
        }
        return k;
    }

    private const string Symbols = " !\"#$%&()*,./:;<=>?@[\\]^_`{|}~+";

    private static bool IsDigit(char c) => (uint)(c - '0') <= 9;

    private static bool IsIgnored(char c) => c == '-' || c == '\'';

    private static int Class(char c) => IsDigit(c) ? 1 : (char.IsLetter(c) ? 2 : 0);

    private static int SymbolRank(char c)
    {
        if (c < 0x20) return -1;
        if (c < 0x80)
        {
            int w = Symbols.IndexOf(c);
            if (w >= 0) return w;
        }
        return Symbols.Length + c;
    }
}
