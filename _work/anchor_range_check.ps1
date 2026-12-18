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

public static class Drv
{
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr extra);

    public static AutomationElement Footer;
    public static AutomationElement ListEl;
    public static double ListLeft, ListTop, ListWidth, ListHeight, Scale;

    public static void Init(IntPtr hwnd)
    {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        if (IsIconic(hwnd)) ShowWindow(hwnd, 9);
        SetForegroundWindow(hwnd);
        Thread.Sleep(300);
        Scale = GetDpiForWindow(hwnd) / 96.0;
        if (Scale <= 0) Scale = 1;
        var root = AutomationElement.FromHandle(hwnd);
        Footer = Find(root, "FooterText");
        var list = Find(root, "ResultsList");
        ListEl = list;
        if (list != null)
        {
            var r = list.Current.BoundingRectangle;
            ListLeft = r.Left; ListTop = r.Top; ListWidth = r.Width; ListHeight = r.Height;
        }
    }

    static AutomationElement Find(AutomationElement root, string id)
    {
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
            if (aid == id) return e;
            ControlType ct = null;
            try { ct = e.Current.ControlType; } catch { }
            if (ct == ControlType.List || ct == ControlType.DataGrid || ct == ControlType.Table) continue;
            var c = walker.GetFirstChild(e);
            while (c != null) { stack.Push(c); c = walker.GetNextSibling(c); }
        }
        return null;
    }

    public static string FooterText()
    {
        try { return Footer == null ? null : Footer.Current.Name; } catch { return null; }
    }

    static void Key(byte vk, bool down)
    {
        bool ext = vk == 0x21 || vk == 0x22 || vk == 0x23 || vk == 0x24 || vk == 0x26 || vk == 0x28;
        keybd_event(vk, 0, (ext ? 1u : 0u) | (down ? 0u : 2u), UIntPtr.Zero);
    }

    public static void Press(byte vk, bool shift)
    {
        if (shift) Key(0x10, true);
        Key(vk, true); Key(vk, false);
        if (shift) Key(0x10, false);
    }

    static void Point(double rows)
    {
        int x = (int)(ListLeft + ListWidth * 0.3);
        int y = (int)(ListTop + 24 * Scale * rows);
        SetCursorPos(x, y);
        Thread.Sleep(30);
    }

    public static void Click(double rows, bool shift)
    {
        Point(rows);
        if (shift) Key(0x10, true);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        if (shift) Key(0x10, false);
    }

    public static bool ScrollTo(double percent)
    {
        try
        {
            var sp = (ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern);
            sp.SetScrollPercent(ScrollPattern.NoScroll, percent);
            return true;
        }
        catch { return false; }
    }

    public static void Wheel(int notches)
    {
        Point(5.5);
        for (int i = 0; i < notches; i++) { mouse_event(0x0800, 0, 0, -120, UIntPtr.Zero); Thread.Sleep(2); }
    }
}
'@

[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or [Drv]::ListHeight -le 0) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }

function Parse([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}

$script:fail = 0
$script:times = New-Object System.Collections.Generic.List[double]

function Wait-Footer([string]$prev, [int]$timeoutMs = 3000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $t = [Drv]::FooterText()
    while ($sw.ElapsedMilliseconds -lt $timeoutMs -and ($t -eq $prev -or $t -notmatch '선택')) {
        Start-Sleep -Milliseconds 15
        $t = [Drv]::FooterText()
    }
    $ms = $sw.ElapsedMilliseconds
    Start-Sleep -Milliseconds 150
    $t2 = [Drv]::FooterText()
    return @{ Text = $t2; Count = (Parse $t2); Ms = $ms; Changed = ($t -ne $prev) }
}

function Step([string]$name, [scriptblock]$act, [scriptblock]$check, [string]$expect) {
    $prev = [Drv]::FooterText()
    & $act
    $r = Wait-Footer $prev
    if ($r.Changed) { $script:times.Add($r.Ms) }
    $ok = & $check $r.Count
    $mark = if ($ok) { '정상' } else { $script:fail++; '실패' }
    $msText = if ($r.Changed) { "$($r.Ms)ms" } else { '변화 없음' }
    Write-Host ("  [{0}] {1,-34} 개수 {2,8:N0}  (기대: {3})  반응 {4}" -f $mark, $name, $r.Count, $expect, $msText)
    return $r.Count
}

">>> 앱에서 n 으로 검색해 둔다 (수정 날짜 오름차순 권장). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (앱을 직접 조작한다, 1~2분)"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
Start-Sleep -Milliseconds 300

"[준비] 맨 위로 이동 → 아래로 스크롤 → 위쪽 항목 클릭 (시작점)"
[Drv]::Click(0.5, $false); Start-Sleep -Milliseconds 300
[Drv]::Press(0x24, $false); Start-Sleep -Milliseconds 400
[Drv]::Wheel(30); Start-Sleep -Milliseconds 400
$c = Step '위쪽 항목 클릭' { [Drv]::Click(3.5, $false) } { param($n) $n -eq 1 } '1'
$h0 = Step 'Shift+Home (처음 시작점 번호 기록)' { [Drv]::Press(0x24, $true) } { param($n) $n -gt 20 } '시작점 번호+1'

"[1] 2,000개 이하 (WPF 처리)"
[Drv]::Wheel(5); Start-Sleep -Milliseconds 400
$c1 = Step '스크롤 뒤 Shift+클릭' { [Drv]::Click(8.5, $true) } { param($n) $n -gt 1 -and $n -le 2000 } '2~2,000'
$d1 = Step 'Shift+↓' { [Drv]::Press(0x28, $true) } { param($n) [math]::Abs($n - $c1) -eq 1 } "$c1 ± 1"
$d2 = Step 'Shift+↑' { [Drv]::Press(0x26, $true) } { param($n) $n -eq $c1 } "$c1"
$d3 = Step 'Shift+↑' { [Drv]::Press(0x26, $true) } { param($n) $n -eq (2 * $c1 - $d1) } "$(2 * $c1 - $d1)"
$h1 = Step 'Shift+Home (처음과 같은가?)' { [Drv]::Press(0x24, $true) } { param($n) [math]::Abs($n - $h0) -le 5 } "$h0"

"[2] 2,000개 넘음 (앱 처리) ↔ 2,000개 이하를 넘나듦"
$e1 = Step 'Shift+End' { [Drv]::Press(0x23, $true) } { param($n) $n -gt 2000 } '2,000 넘음'
$x = Step 'Shift+↑' { [Drv]::Press(0x26, $true) } { param($n) [math]::Abs($n - ($e1 - 1)) -le 2 } "$($e1 - 1)"
$h2 = Step 'Shift+Home (시작점 그대로?)' { [Drv]::Press(0x24, $true) } { param($n) [math]::Abs($n - $h1) -le 5 } "$h1"
$x = Step 'Shift+↓' { [Drv]::Press(0x28, $true) } { param($n) [math]::Abs($n - ($h2 - 1)) -le 2 } "$($h2 - 1)"

"[3] Shift+PageDown 으로 2,000개를 넘긴 뒤 Shift+PageUp 으로 되돌림"
$n = 0; $last = [Drv]::FooterText(); $cnt = Parse $last; $pd = 0; $stuck = 0
while ($cnt -le 2000 -and $pd -lt 400) {
    [Drv]::Press(0x22, $true); $pd++
    $r = Wait-Footer $last 1500
    if ($r.Changed) { $script:times.Add($r.Ms) } else { $stuck++ }
    $last = $r.Text; $cnt = $r.Count
}
$okPd = $cnt -gt 2000 -and $stuck -le 1
if (-not $okPd) { $script:fail++ }
Write-Host ("  [{0}] Shift+PageDown {1}번 → 개수 {2:N0} (반응 없던 번 {3})" -f $(if ($okPd) { '정상' } else { '실패' }), $pd, $cnt, $stuck)
$pu = 0; $stuck = 0
while ($cnt -gt 2000 -and $pu -lt 400) {
    [Drv]::Press(0x21, $true); $pu++
    $r = Wait-Footer $last 1500
    if ($r.Changed) { $script:times.Add($r.Ms) } else { $stuck++ }
    $last = $r.Text; $cnt = $r.Count
}
$okPu = $cnt -le 2000 -and $stuck -le 1
if (-not $okPu) { $script:fail++ }
Write-Host ("  [{0}] Shift+PageUp {1}번 → 개수 {2:N0} (반응 없던 번 {3})" -f $(if ($okPu) { '정상' } else { '실패' }), $pu, $cnt, $stuck)
$h3 = Step 'Shift+Home (시작점 그대로?)' { [Drv]::Press(0x24, $true) } { param($n) [math]::Abs($n - $h1) -le 5 } "$h1"

"[4] 멀리 스크롤한 뒤 Shift+클릭 (2,000개 넘는 범위를 마우스로)"
if (-not [Drv]::ScrollTo(50)) { [Drv]::Wheel(800) }
Start-Sleep -Milliseconds 1000
$s4 = Step '멀리 스크롤 뒤 Shift+클릭' { [Drv]::Click(8.5, $true) } { param($n) $n -gt 2000 } '2,000 넘음'
$h4 = Step 'Shift+Home (시작점 그대로?)' { [Drv]::Press(0x24, $true) } { param($n) [math]::Abs($n - $h1) -le 5 } "$h1"

"[정리] Esc 로 선택 해제"
[Drv]::Press(0x1B, $false); Start-Sleep -Milliseconds 500
$endText = [Drv]::FooterText()
$okEsc = $endText -notmatch '선택'
if (-not $okEsc) { $script:fail++ }
Write-Host ("  [{0}] Esc → 하단: {1}" -f $(if ($okEsc) { '정상' } else { '실패' }), $endText)

""
$t = $script:times
if ($t.Count -gt 0) {
    $sorted = $t | Sort-Object
    $med = $sorted[[int]($sorted.Count / 2)]
    "키 · 클릭 반응 (하단이 바뀔 때까지, $($t.Count)번): 중앙 $med ms / 최대 $([math]::Round(($t | Measure-Object -Maximum).Maximum)) ms"
    "  (2,000개 이하는 하단 갱신 타이머 120ms가 더해진다)"
}
if ($script:fail -eq 0) { "판정: 정상 - 시작점이 끝까지 그대로이고, 범위 끝만 움직인다 (2,000개 이하 · 넘음 · 넘나듦 · 마우스 모두)" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
