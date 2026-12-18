$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, WindowsBase -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;

public static class HoldProbe
{
    [DllImport("user32.dll", SetLastError = true)]
    static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);

    static volatile bool _run;
    static Thread _t;
    static readonly List<double[]> _holds = new List<double[]>();
    static Stopwatch _sw;
    public static double MaxMs;
    public static int Pings;
    public static int Failed;

    public static void Start(IntPtr h)
    {
        _holds.Clear(); MaxMs = 0; Pings = 0; Failed = 0;
        _sw = Stopwatch.StartNew();
        _run = true;
        _t = new Thread(() =>
        {
            while (_run)
            {
                double t0 = _sw.Elapsed.TotalMilliseconds;
                IntPtr r;
                IntPtr ok = SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 0, 10000, out r);
                double d = _sw.Elapsed.TotalMilliseconds - t0;
                Pings++;
                if (ok == IntPtr.Zero) Failed++;
                if (d > MaxMs) MaxMs = d;
                if (d >= 50) lock (_holds) _holds.Add(new[] { t0 / 1000.0, d });
                Thread.Sleep(2);
            }
        });
        _t.IsBackground = true;
        _t.Start();
    }

    public static double NowSec { get { return _sw.Elapsed.TotalSeconds; } }

    public static double[][] Stop()
    {
        _run = false;
        _t.Join();
        lock (_holds) return _holds.ToArray();
    }

    public static string FindText(IntPtr hwnd, string id)
    {
        var root = AutomationElement.FromHandle(hwnd);
        var walker = TreeWalker.RawViewWalker;
        var stack = new Stack<AutomationElement>();
        stack.Push(root);
        int visited = 0;
        while (stack.Count > 0 && visited < 5000)
        {
            var e = stack.Pop();
            visited++;
            string aid = "";
            try { aid = e.Current.AutomationId; } catch { }
            if (aid == id) { try { return e.Current.Name; } catch { return null; } }
            ControlType ct = null;
            try { ct = e.Current.ControlType; } catch { }
            if (ct == ControlType.List || ct == ControlType.DataGrid || ct == ControlType.Table) continue;
            var c = walker.GetFirstChild(e);
            while (c != null) { stack.Push(c); c = walker.GetNextSibling(c); }
        }
        return null;
    }
}
'@

function Get-Footer {
    $text = [HoldProbe]::FindText($hwnd, 'FooterText')
    if (-not $text) { return @{ Text = '(하단 문구를 읽지 못함)'; Count = -1; IsSel = $false } }
    $m = [regex]::Match($text, '\d{1,3}(,\d{3})+|\d+')
    $n = if ($m.Success) { [int]($m.Value -replace ',', '') } else { -1 }
    return @{ Text = $text; Count = $n; IsSel = ($text -match '선택') }
}

function Measure-Holds([string]$label, [string[]]$files) {
    Remove-Item $files -ErrorAction SilentlyContinue
    [HoldProbe]::Start($hwnd)
    $at = 3
    foreach ($f in $files) {
        while ([HoldProbe]::NowSec -lt $at) { Start-Sleep -Milliseconds 50 }
        Set-Content $f 'x'
        Write-Host "    $([math]::Round([HoldProbe]::NowSec, 1))초: $f 만듦 → 자동 재검색이 돈다"
        $at += 6
    }
    while ([HoldProbe]::NowSec -lt 15) { Start-Sleep -Milliseconds 100 }
    $holds = @([HoldProbe]::Stop())
    $failed = [HoldProbe]::Failed
    $max = [math]::Round([HoldProbe]::MaxMs)
    $big = @($holds | Where-Object { $_[1] -ge 100 })
    $list = ($big | ForEach-Object { "{0:F0}" -f $_[1] }) -join ' / '
    if (-not $list) { $list = '없음' }
    Write-Host "    100ms 넘게 응답 없음: $($big.Count)번 ($list ms)"
    Write-Host "    가장 길게 붙잡은 시간: $max ms"
    return @{ Max = $max; Failed = $failed }
}

$filesA = @('D:\n새로고침확인1.txt', 'D:\n새로고침확인2.txt')
$filesB = @('D:\n새로고침확인3.txt', 'D:\n새로고침확인4.txt')

"[1] 비교용: 선택 없이 15초 측정"
">>> 앱에서 n 검색 → Esc 로 선택을 모두 푼다"
Read-Host "준비됐으면 Enter (15초 동안 앱을 건드리지 않는다)"
$a = Measure-Holds '선택 없음' $filesA
Remove-Item $filesA -ErrorAction SilentlyContinue
if ($a.Failed -gt 0) { "판정: 확인 불가 - 앱에 신호를 보내지 못했다 (VS Code 터미널을 관리자로 열었는지 확인)"; return }

""
"[2] 대량 선택 상태로 15초 측정"
">>> 앱에서 맨 위 행 클릭 → Shift+End (하단에 'N개 선택'이 나온 상태로 둔다)"
Read-Host "준비됐으면 Enter (15초 동안 앱을 건드리지 않는다)"
$before = Get-Footer
"    시작 전 하단: $($before.Text)"
if (-not $before.IsSel -or $before.Count -le 2000) { "    하단이 2,000개 넘는 선택 문구가 아니다 → 다시 준비해서 실행"; return }
$b = Measure-Holds '대량 선택' $filesB
$after = Get-Footer
Remove-Item $filesB -ErrorAction SilentlyContinue
"    끝난 뒤 하단: $($after.Text)"

""
"선택 없음 최대: $($a.Max) ms / 대량 선택 최대: $($b.Max) ms  (고치기 전 대량 선택: 재검색마다 약 2,200ms)"
$extra = $b.Max - $a.Max
if ($b.Max -le 500 -and $extra -le 200) { "판정(멈춤): 정상 - 대량 선택 상태의 재검색이 선택 없을 때와 비슷하다 (차이 $extra ms)" }
elseif ($b.Max -le 1000) { "판정(멈춤): 느림 - 선택 없을 때보다 $extra ms 더 멈춘다 (이 결과를 보내 주세요)" }
else { "판정(멈춤): 실패 - 1초 넘게 멈췄다 (이 결과를 보내 주세요)" }

$diff = $after.Count - $before.Count
"선택 개수: $($before.Count) → $($after.Count) (차이 $diff)"
if (-not $after.IsSel) { "판정(선택): 실패 - 재검색 뒤 하단에 선택 문구가 없다 (선택이 풀렸거나 하단 문구가 덮였다)" }
elseif ($after.Count -gt 2000 -and [math]::Abs($diff) -le 20) { "판정(선택): 정상 - 재검색 뒤에도 대량 선택이 유지되고 하단에 선택 개수가 남는다" }
else { "판정(선택): 실패 - 선택 개수가 크게 바뀌었다 (이 결과를 보내 주세요)" }
