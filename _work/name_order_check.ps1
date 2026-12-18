Add-Type -TypeDefinition @'
public static class NatCheck2b
{
    const string Symbols = " !\"#$%&()*,./:;<=>?@[\\]^_`{|}~+";
    static bool D(char c) { return c >= '0' && c <= '9'; }
    static bool Ign(char c) { return c == '-' || c == '\''; }
    static int Cls(char c) { return D(c) ? 1 : (char.IsLetter(c) ? 2 : 0); }
    static int SymRank(char c)
    {
        if (c < 0x20) return -1;
        if (c < 0x80) { int w = Symbols.IndexOf(c); if (w >= 0) return w; }
        return Symbols.Length + c;
    }
    public static int Compare(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            char ca = a[i], cb = b[j];
            if (ca == cb && !D(ca)) { i++; j++; continue; }
            if (Ign(ca)) { i++; continue; }
            if (Ign(cb)) { j++; continue; }
            if (D(ca) && D(cb))
            {
                int si = i, sj = j;
                while (i < a.Length && a[i] == '0') i++;
                while (j < b.Length && b[j] == '0') j++;
                int ni = i, nj = j;
                while (i < a.Length && D(a[i])) i++;
                while (j < b.Length && D(b[j])) j++;
                int la = i - ni, lb = j - nj;
                if (la != lb) return la < lb ? -1 : 1;
                for (int q = 0; q < la; q++)
                    if (a[ni + q] != b[nj + q]) return a[ni + q] < b[nj + q] ? -1 : 1;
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
}
'@ -ErrorAction SilentlyContinue

$sets = @(
    @("D:\name_small_asc.csv",  "적은 결과 오름차순", 1),
    @("D:\name_small_desc.csv", "적은 결과 내림차순", -1),
    @("D:\name_big_asc.csv",    "많은 결과 오름차순", 1),
    @("D:\name_big_desc.csv",   "많은 결과 내림차순", -1)
)
$allOk = $true
$app = Get-Process HdrTracer -ErrorAction SilentlyContinue | Select-Object -First 1
$exe = 'D:\My App\HdrTracer\HdrTracer.exe'
if ($app) { try { $exe = $app.MainModule.FileName } catch { } }
$since = if ($app) { $app.StartTime } elseif (Test-Path $exe) { (Get-Item $exe).LastWriteTime } else { [datetime]::MinValue }
$ver = if (Test-Path $exe) { (Get-Item $exe).VersionInfo.ProductVersion } else { '?' }
"앱 버전 $ver / 기준 시각 {0:yyyy-MM-dd HH:mm:ss} ({1}) 이후에 내보낸 CSV만 판정한다" -f $since, $(if ($app) { '지금 켜진 앱이 시작한 시각' } else { '설치된 exe 시각' })
""
foreach ($s in $sets) {
    $file = $s[0]; $label = $s[1]; $dir = $s[2]
    if (-not (Test-Path $file)) { "${label}: $file 없음 → 확인 필요"; $allOk = $false; continue }
    $t = (Get-Item $file).LastWriteTime
    if ($t -lt $since) { "${label}: $file 이 기준 시각보다 먼저 저장됨 ({0:yyyy-MM-dd HH:mm:ss}) → 지금 앱에서 다시 내보내야 함" -f $t; $allOk = $false; continue }
    "${label}: $file 저장 {0:yyyy-MM-dd HH:mm:ss}" -f $t
    $names = @(Import-Csv $file -Header Name,Path,Size,Date -Encoding UTF8 | Select-Object -Skip 1 | ForEach-Object { $_.Name })
    $bad = 0; $mixed = 0; $caseOnly = 0; $ordDiff = 0; $samples = @()
    for ($k = 0; $k -lt $names.Count; $k++) {
        $n = $names[$k]
        if ($n -cmatch '[a-z]' -and $n -cmatch '[A-Z]') { $mixed++ }
        if ($k -eq 0) { continue }
        $p = $names[$k - 1]
        $c = [NatCheck2b]::Compare($p, $n) * $dir
        if ($c -gt 0) { $bad++; if ($samples.Count -lt 5) { $samples += "   $($k)줄 (비교값 $([NatCheck2b]::Compare($p, $n))): [$p] → [$n]" } }
        if ($p -ne $n -and $p -ieq $n) { $caseOnly++ }
        if ([string]::CompareOrdinal($p, $n) * $dir -gt 0 -and $c -le 0) { $ordDiff++ }
    }
    $ok = ($names.Count -gt 1 -and $bad -eq 0)
    if (-not $ok) { $allOk = $false }
    "${label}: $($names.Count)줄 / 순서 어긋남 $bad / 대소문자 섞인 이름 $mixed / 대소문자만 다른 이웃 $caseOnly / 글자코드 순서와 다른 이웃 $ordDiff → " + $(if ($ok) { "정상" } else { "확인 필요" })
    $samples
}
""
"종합 판정: " + $(if ($allOk) { "정상" } else { "확인 필요" })
