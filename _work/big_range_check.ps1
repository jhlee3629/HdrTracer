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

    public static void ClickY(double y, bool shift)
    {
        int x = (int)(ListLeft + ListWidth * 0.3);
        SetCursorPos(x, (int)y);
        Thread.Sleep(30);
        if (shift) Key(0x10, true);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        if (shift) Key(0x10, false);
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
$script:slow = 0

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

function Step([string]$name, [scriptblock]$act, [scriptblock]$check, [string]$expect, [int]$limitMs = 500) {
    $prev = [Drv]::FooterText()
    & $act
    $r = Wait-Footer $prev
    $ok = & $check $r.Count
    $fast = $r.Changed -and $r.Ms -le $limitMs
    if (-not $ok) { $script:fail++ }
    if ($ok -and -not $fast) { $script:slow++ }
    $mark = if (-not $ok) { '실패' } elseif (-not $fast) { '느림' } else { '정상' }
    $msText = if ($r.Changed) { "$($r.Ms)ms" } else { '변화 없음' }
    Write-Host ("  [{0}] {1,-30} 개수 {2,9:N0}  (기대: {3})  반응 {4}" -f $mark, $name, $r.Count, $expect, $msText)
    return $r.Count
}

function Get-Total {
    [Drv]::Press(0x1B, $false); Start-Sleep -Milliseconds 600
    $t = [Drv]::FooterText()
    if ($t -match '선택') { return -1 }
    return (Parse $t)
}

">>> 앱에서 n 으로 검색해 둔다 (수정 날짜 오름차순 권장). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (앱을 직접 조작한다, 약 1분)"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
Start-Sleep -Milliseconds 300
[Drv]::Click(0.5, $false); Start-Sleep -Milliseconds 300

"[1] 중간 행 클릭 → Shift+End → 바로 선택되고 하단 개수가 맞다"
$N = Get-Total
if ($N -le 4000) { "  전체 결과 개수를 읽지 못했거나 4,000개 이하이다 ($N) → n 검색 상태에서 다시 실행"; return }
"  전체 결과: $('{0:N0}' -f $N)개"
if (-not [Drv]::ScrollTo(50)) { "  목록을 스크롤하지 못함 → 중단"; return }
Start-Sleep -Milliseconds 600
$x = Step '중간 행 클릭' { [Drv]::Click(5.5, $false) } { param($cnt) $cnt -eq 1 } '1'
$h = Step 'Shift+Home (중간 행 번호 확인)' { [Drv]::Press(0x24, $true) } { param($cnt) $cnt -gt $N * 0.3 -and $cnt -lt $N * 0.7 } '전체의 30~70%'
$a = $h - 1
$e = Step 'Shift+End' { [Drv]::Press(0x23, $true) } { param($cnt) [math]::Abs($cnt - ($N - $a)) -le 5 } ("{0:N0} (전체 - 중간 행 번호)" -f ($N - $a))

"[2] Shift를 누른 채 ↑ · ↓ · PageUp · PageDown · Home을 여러 번 → 범위가 바로 움직이고 개수가 따라간다"
$cur = $e
for ($i = 1; $i -le 5; $i++) { $exp = $cur - 1; $cur = Step "Shift+↑ ($i)" { [Drv]::Press(0x26, $true) } { param($cnt) [math]::Abs($cnt - $exp) -le 2 } ("{0:N0}" -f $exp) }
for ($i = 1; $i -le 5; $i++) { $exp = $cur + 1; $cur = Step "Shift+↓ ($i)" { [Drv]::Press(0x28, $true) } { param($cnt) [math]::Abs($cnt - $exp) -le 2 } ("{0:N0}" -f $exp) }
for ($i = 1; $i -le 3; $i++) { $old = $cur; $cur = Step "Shift+PageUp ($i)" { [Drv]::Press(0x21, $true) } { param($cnt) $cnt -lt $old -and $cnt -gt $old - 200 } ("{0:N0}보다 조금 적음" -f $old) }
for ($i = 1; $i -le 3; $i++) { $old = $cur; $cur = Step "Shift+PageDown ($i)" { [Drv]::Press(0x22, $true) } { param($cnt) $cnt -gt $old -and $cnt -lt $old + 200 } ("{0:N0}보다 조금 많음" -f $old) }
$x = Step 'Shift+Home' { [Drv]::Press(0x24, $true) } { param($cnt) [math]::Abs($cnt - $h) -le 5 } ("{0:N0} (중간 행까지)" -f $h)
$x = Step 'Shift+End' { [Drv]::Press(0x23, $true) } { param($cnt) [math]::Abs($cnt - ($N - $a)) -le 5 } ("{0:N0}" -f ($N - $a))

"[3] 맨 위 클릭 → 스크롤 → 맨 아래 Shift+클릭 → 바로 선택된다"
$N = Get-Total
"  전체 결과: $('{0:N0}' -f $N)개"
[Drv]::ScrollTo(0) | Out-Null; Start-Sleep -Milliseconds 500
$x = Step '맨 위 행 클릭' { [Drv]::Click(0.5, $false) } { param($cnt) $cnt -eq 1 } '1'
[Drv]::ScrollTo(100) | Out-Null; Start-Sleep -Milliseconds 700
$lastY = [Drv]::ListTop + [Drv]::ListHeight - 26 * [Drv]::Scale
$x = Step '맨 아래 행 Shift+클릭' { [Drv]::ClickY($lastY, $true) } { param($cnt) [math]::Abs($cnt - $N) -le 5 } ("{0:N0} (전체)" -f $N)

"[4] 자동 재검색이 도는 중에도 Shift+↑ 가 빠짐없이 먹힌다 (n 파일 3개를 만들어 재검색을 일으킴)"
$reFiles = @('D:\n키확인1.txt', 'D:\n키확인2.txt', 'D:\n키확인3.txt')
Remove-Item $reFiles -ErrorAction SilentlyContinue
$cur = [Drv]::FooterText() | ForEach-Object { Parse $_ }
for ($i = 1; $i -le 18; $i++) {
    if ($i -eq 1 -or $i -eq 7 -or $i -eq 13) { Set-Content $reFiles[[int](($i - 1) / 6)] 'x' }
    $exp = $cur - 1
    $cur = Step "Shift+↑ ($i)" { [Drv]::Press(0x26, $true) } { param($cnt) [math]::Abs($cnt - $exp) -le 2 } ("{0:N0}" -f $exp)
    Start-Sleep -Milliseconds 150
}
Remove-Item $reFiles -ErrorAction SilentlyContinue

"[정리] Esc 로 선택 해제"
[Drv]::Press(0x1B, $false); Start-Sleep -Milliseconds 500
$endText = [Drv]::FooterText()
$okEsc = $endText -notmatch '선택'
if (-not $okEsc) { $script:fail++ }
Write-Host ("  [{0}] Esc → 하단: {1}" -f $(if ($okEsc) { '정상' } else { '실패' }), $endText)

""
"반응 기준: 하단 개수가 500ms 안에 바뀌면 '바로' 된 것으로 본다 (2,000개 이하는 하단 갱신 타이머 120ms 포함)"
if ($script:fail -eq 0 -and $script:slow -eq 0) { "판정: 정상 - 세 항목 모두 바로 선택되고 개수가 맞다" }
elseif ($script:fail -eq 0) { "판정: 개수는 모두 맞지만 500ms 넘게 걸린 곳이 $($script:slow)곳 있다 (이 출력을 보내 주세요)" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
