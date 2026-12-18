Add-Type -TypeDefinition @'
public static class NatCheck4b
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

$dir = 'D:\정렬확인'
$csv = 'D:\sort_rename.csv'
$base = @('a1.txt', 'a2.txt', 'a10.txt', 'a20.txt', 'b1.txt', 'B3.txt', 'C5.txt', 'c10.txt', 'c50.txt', '파일_1.txt', '파일_2.txt', '파일_10.txt')
$renames = [ordered]@{
    'a20.txt'     = 'b2.txt'
    'c50.txt'     = 'a3.txt'
    '파일_10.txt' = 'C7.txt'
    'b1.txt'      = '파일_5.txt'
}

if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
New-Item -ItemType Directory $dir -Force | Out-Null
foreach ($n in $base) { Set-Content (Join-Path $dir $n) x }
Remove-Item $csv -ErrorAction SilentlyContinue
"[1] 기본 파일 $($base.Count)개 준비: $dir"
""
">>> 앱 검색창에 다음을 넣고 Enter → '이름' 헤더로 오름차순 정렬"
"    * D:\정렬확인\"
Read-Host "12개가 보이면 Enter (이름을 바꾼다)"

foreach ($k in $renames.Keys) { Rename-Item (Join-Path $dir $k) $renames[$k] }
"[2] 이름 바꿈: " + (($renames.Keys | ForEach-Object { "$_ → $($renames[$_])" }) -join ', ')
""
">>> 앱 목록에 바뀐 이름이 나타날 때까지 몇 초 기다린 뒤 (검색 다시 하지 말 것)"
"    HdrTracer ▼ → 결과 내보내기 (CSV) → $csv 로 저장"
Read-Host "저장했으면 Enter (판별한다)"

if (-not (Test-Path $csv)) { "판정: 확인 필요 - $csv 가 없음"; return }
$names = @(Import-Csv $csv -Header Name,Path,Size,Date -Encoding UTF8 | Select-Object -Skip 1 | ForEach-Object { $_.Name })
$final = @($base | Where-Object { -not $renames.Contains($_) }) + @($renames.Values)
$oldNames = @($renames.Keys)
$got = @($names | Where-Object { $final -ccontains $_ })
$stale = @($names | Where-Object { $oldNames -ccontains $_ })
$missing = @($final | Where-Object { $got -cnotcontains $_ })
$expected = [System.Collections.Generic.List[string]]::new()
foreach ($n in $final) { $expected.Add($n) }
$expected.Sort([System.Comparison[string]] { param($x, $y) [NatCheck4b]::Compare($x, $y) })

"[3] 앱 순서   : $($got -join '  ')"
"    기대 순서 : $($expected -join '  ')"
if ($missing.Count -gt 0) { "    목록에 없는 새 이름: $($missing -join ', ')" }
if ($stale.Count -gt 0)   { "    목록에 남은 옛 이름: $($stale -join ', ')" }

$same = ($missing.Count -eq 0 -and $stale.Count -eq 0 -and $got.Count -eq $expected.Count)
if ($same) { for ($i = 0; $i -lt $got.Count; $i++) { if ($got[$i] -cne $expected[$i]) { $same = $false; break } } }
""
"판정: " + $(if ($same) { "정상 - 이름 바꾼 4개가 모두 새 이름 자리로 갔고 옛 이름은 남지 않았다" } else { "확인 필요" })
""
$ans = Read-Host "테스트 폴더와 CSV를 지울까요? (y/n)"
if ($ans -eq 'y') { Remove-Item $dir -Recurse -Force; Remove-Item $csv -ErrorAction SilentlyContinue; "지웠다" }
