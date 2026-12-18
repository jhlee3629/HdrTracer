param([int]$Max = 400000)

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class NameCmp
{
    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] public static extern int StrCmpLogicalW(string a, string b);

    static bool IsDigit(char c) { return (uint)(c - '0') <= 9; }

    public static int App(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            char ca = a[i], cb = b[j];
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
                int c = string.CompareOrdinal(a, ni, b, nj, la);
                if (c != 0) return c < 0 ? -1 : 1;
                int za = ni - si, zb = nj - sj;
                if (za != zb) return za < zb ? -1 : 1;
                continue;
            }
            if (ca != cb)
            {
                char ua = char.ToUpperInvariant(ca), ub = char.ToUpperInvariant(cb);
                if (ua != ub) return ua < ub ? -1 : 1;
            }
            i++; j++;
        }
        int ra = a.Length - i, rb = b.Length - j;
        return ra == rb ? 0 : (ra < rb ? -1 : 1);
    }


    const string Symbols = " !\"#$%&()*,./:;<=>?@[\\]^_`{|}~+";
    static bool Ign(char c) { return c == '-' || c == '\''; }
    static int Cls(char c) { return IsDigit(c) ? 1 : (char.IsLetter(c) ? 2 : 0); }

    static int SymRank(char c)
    {
        if (c < 0x20) return -1;
        if (c < 0x80) { int w = Symbols.IndexOf(c); if (w >= 0) return w; }
        return Symbols.Length + c;
    }

    public static int New(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            char ca = a[i], cb = b[j];
            if (ca == cb && !IsDigit(ca)) { i++; j++; continue; }
            if (Ign(ca)) { i++; continue; }
            if (Ign(cb)) { j++; continue; }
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
                int c = string.CompareOrdinal(a, ni, b, nj, la);
                if (c != 0) return c < 0 ? -1 : 1;
                int za = ni - si, zb = nj - sj;
                if (za != zb) return za > zb ? -1 : 1;
                continue;
            }
            int ka = Cls(ca), kb = Cls(cb);
            if (ka != kb) return ka < kb ? -1 : 1;
            if (ka == 0)
            {
                int ra = SymRank(ca), rb = SymRank(cb);
                if (ra != rb) return ra < rb ? -1 : 1;
            }
            else
            {
                char ua = char.ToUpperInvariant(ca), ub = char.ToUpperInvariant(cb);
                if (ua != ub) return ua < ub ? -1 : 1;
            }
            i++; j++;
        }
        while (i < a.Length && Ign(a[i])) i++;
        while (j < b.Length && Ign(b[j])) j++;
        bool ea = i >= a.Length, eb = j >= b.Length;
        return ea == eb ? 0 : (ea ? -1 : 1);
    }

    public static ulong Prefix(string s, int start)
    {
        ulong k = 0;
        bool stop = false;
        int end = start + 4;
        int p = 0, q = 0;
        while (p < end)
        {
            while (!stop && q < s.Length && Ign(s[q])) q++;
            char c;
            if (stop || q >= s.Length) c = '\0';
            else if (IsDigit(s[q])) { c = '0'; stop = true; }
            else if (Cls(s[q]) == 0)
            {
                int w = s[q] < 0x80 ? Symbols.IndexOf(s[q]) : -1;
                if (w >= 0) c = (char)(w + 2);
                else { c = s[q] < 0x20 ? '\u0001' : (char)(Symbols.Length + 2); stop = true; }
            }
            else c = char.ToUpperInvariant(s[q]);
            if (p >= start) k = (k << 16) | c;
            p++; q++;
        }
        return k;
    }

    public static long SortWith(string[] src, int rule, out string[] sorted)
    {
        sorted = (string[])src.Clone();
        var sw = Stopwatch.StartNew();
        if (rule == 0) Array.Sort(sorted, (x, y) => App(x, y));
        else if (rule == 1) Array.Sort(sorted, (x, y) => New(x, y));
        else Array.Sort(sorted, (x, y) => StrCmpLogicalW(x, y));
        return sw.ElapsedMilliseconds;
    }

    public static int PrefixBreaks(string[] byNew)
    {
        int bad = 0;
        for (int k = 1; k < byNew.Length; k++)
        {
            ulong p0 = Prefix(byNew[k - 1], 0), q0 = Prefix(byNew[k], 0);
            if (p0 > q0) { bad++; continue; }
            if (p0 == q0 && Prefix(byNew[k - 1], 4) > Prefix(byNew[k], 4)) bad++;
        }
        return bad;
    }

    public static string[] Diff2(string[] byExplorer, int rule, int top)
    {
        var tally = new Dictionary<string, int>();
        var ex = new Dictionary<string, string>();
        int bad = 0;
        for (int k = 1; k < byExplorer.Length; k++)
        {
            string a = byExplorer[k - 1], b = byExplorer[k];
            int r = rule == 0 ? App(a, b) : New(a, b);
            if (r <= 0) continue;
            if (StrCmpLogicalW(a, b) == 0) continue;
            bad++;
            int i = 0;
            while (i < a.Length && i < b.Length && char.ToUpperInvariant(a[i]) == char.ToUpperInvariant(b[i])) i++;
            char ca = i < a.Length ? a[i] : '\0', cb = i < b.Length ? b[i] : '\0';
            string key = Kind(ca) + " 앞에 " + Kind(cb);
            int n; tally.TryGetValue(key, out n); tally[key] = n + 1;
            if (!ex.ContainsKey(key)) ex[key] = a + "  <  " + b;
        }
        var list = new List<KeyValuePair<string, int>>(tally);
        list.Sort((x, y) => y.Value.CompareTo(x.Value));
        var res = new List<string>();
        res.Add("BAD " + bad);
        for (int q = 0; q < list.Count && q < top; q++) res.Add(list[q].Value + "|" + list[q].Key + "|" + ex[list[q].Key]);
        return res.ToArray();
    }
    public static string[] Collect(string[] roots, int max)
    {
        var set = new HashSet<string>(StringComparer.Ordinal);
        var st = new Stack<string>();
        foreach (var r in roots) if (Directory.Exists(r)) st.Push(r);
        while (st.Count > 0 && set.Count < max)
        {
            var d = st.Pop();
            try { foreach (var f in Directory.GetFiles(d)) { set.Add(Path.GetFileName(f)); if (set.Count >= max) break; } } catch { }
            try { foreach (var s in Directory.GetDirectories(d)) { set.Add(Path.GetFileName(s)); st.Push(s); } } catch { }
        }
        var a = new string[set.Count];
        set.CopyTo(a);
        return a;
    }

    public static long SortMs(string[] src, bool explorer, out string[] sorted)
    {
        sorted = (string[])src.Clone();
        var sw = Stopwatch.StartNew();
        if (explorer) Array.Sort(sorted, (x, y) => StrCmpLogicalW(x, y));
        else Array.Sort(sorted, (x, y) => App(x, y));
        return sw.ElapsedMilliseconds;
    }

    static string Kind(char c)
    {
        if (c == '\0') return "(끝)";
        if (IsDigit(c)) return "숫자";
        if (char.IsLetter(c)) return c < 128 ? "영문자" : (c >= 0xAC00 && c <= 0xD7A3 ? "한글" : "기타 글자");
        if (char.IsWhiteSpace(c)) return "공백";
        return "'" + c + "'";
    }

    public static string[] Diff(string[] byExplorer, int top)
    {
        var tally = new Dictionary<string, int>();
        var ex = new Dictionary<string, string>();
        int bad = 0;
        for (int k = 1; k < byExplorer.Length; k++)
        {
            string a = byExplorer[k - 1], b = byExplorer[k];
            if (App(a, b) <= 0) continue;
            if (StrCmpLogicalW(a, b) == 0) continue;
            bad++;
            int i = 0;
            while (i < a.Length && i < b.Length && char.ToUpperInvariant(a[i]) == char.ToUpperInvariant(b[i])) i++;
            char ca = i < a.Length ? a[i] : '\0', cb = i < b.Length ? b[i] : '\0';
            string key = Kind(ca) + " 앞에 " + Kind(cb);
            int n; tally.TryGetValue(key, out n); tally[key] = n + 1;
            if (!ex.ContainsKey(key)) ex[key] = a + "  <  " + b;
        }
        var list = new List<KeyValuePair<string, int>>(tally);
        list.Sort((x, y) => y.Value.CompareTo(x.Value));
        var res = new List<string>();
        res.Add("BAD " + bad);
        for (int q = 0; q < list.Count && q < top; q++) res.Add(list[q].Value + "|" + list[q].Key + "|" + ex[list[q].Key]);
        return res.ToArray();
    }
}
'@

">>> 탐색기(StrCmpLogicalW) · 지금 앱 규칙 · 새 규칙(탐색기에 맞춘 안)의 이름 순서를 이 PC의 실제 파일 이름으로 비교한다"
">>> 앱은 건드리지 않는다. 파일 이름을 읽기만 한다 (최대 $Max 개, 3~4분)"
Read-Host "준비됐으면 Enter"
$roots = @('C:\Windows', 'C:\Program Files', 'C:\Program Files (x86)', 'C:\ProgramData', $env:USERPROFILE, 'D:\')
$sw = [Diagnostics.Stopwatch]::StartNew()
$names = [NameCmp]::Collect($roots, $Max)
"이름 {0:N0}개 모음 ({1:N1}초)" -f $names.Count, $sw.Elapsed.TotalSeconds

$t0 = $null; $t1 = $null; $t2 = $null
$ms0 = [NameCmp]::SortWith($names, 0, [ref]$t0)
$ms1 = [NameCmp]::SortWith($names, 1, [ref]$t1)
$ms2 = [NameCmp]::SortWith($names, 2, [ref]$t2)
"정렬 시간: 지금 규칙 {0:N0}ms / 새 규칙 {1:N0}ms / 탐색기 함수 {2:N0}ms" -f $ms0, $ms1, $ms2

$pb = [NameCmp]::PrefixBreaks($t1)
"새 규칙의 앞 글자 키(Prefix)가 새 규칙 정렬 순서와 어긋나는 곳: {0:N0} (0 이어야 한다)" -f $pb

foreach ($rule in @(0, 1)) {
    $label = if ($rule -eq 0) { '지금 규칙' } else { '새 규칙' }
    $d = [NameCmp]::Diff2($t2, $rule, 12)
    $bad = [int](($d[0] -split ' ')[1])
    ""
    "{0}: 탐색기 순서와 다른 이웃 쌍 {1:N0} / {2:N0} ({3:P3})" -f $label, $bad, ($names.Count - 1), ($bad / [math]::Max(1, $names.Count - 1))
    for ($i = 1; $i -lt $d.Count; $i++) {
        $p = $d[$i] -split '\|', 3
        "  {0,7:N0}  {1}    예: {2}" -f [int]$p[0], $p[1], $p[2]
    }
}
