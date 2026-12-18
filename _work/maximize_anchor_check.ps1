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
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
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

    public static bool Maximized(IntPtr h) { return IsZoomed(h); }

    public static string FocusName()
    {
        try
        {
            var f = AutomationElement.FocusedElement;
            if (f == null) return "(없음)";
            var id = f.Current.AutomationId;
            var ct = f.Current.ControlType.ProgrammaticName.Replace("ControlType.", "");
            return string.IsNullOrEmpty(id) ? ct : id + " (" + ct + ")";
        }
        catch { return "(읽지 못함)"; }
    }
    public static void Show(IntPtr h, int cmd) { ShowWindow(h, cmd); }

    public static void Wheel(int notches)
    {
        Point(5.5);
        for (int i = 0; i < notches; i++) { mouse_event(0x0800, 0, 0, -120, UIntPtr.Zero); Thread.Sleep(2); }
    }
}
'@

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
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (앱을 직접 조작한다, 약 30초)"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or [Drv]::ListHeight -le 0) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }
$wasMax = [Drv]::Maximized($hwnd)
if ($wasMax) { [Drv]::Show($hwnd, 9); Start-Sleep -Milliseconds 1200; [Drv]::Init($hwnd) }
Start-Sleep -Milliseconds 300

"[준비] 맨 위로 이동 → 아래로 스크롤 → 항목 A 클릭 (시작점)"
[Drv]::Click(0.5, $false); Start-Sleep -Milliseconds 300
[Drv]::Press(0x24, $false); Start-Sleep -Milliseconds 400
[Drv]::Wheel(30); Start-Sleep -Milliseconds 500
$x = Step '항목 A 클릭' { [Drv]::Click(3.5, $false) } { param($cnt) $cnt -eq 1 } '1'
$h0 = Step 'Shift+Home (A의 번호 기록)' { [Drv]::Press(0x24, $true) } { param($cnt) $cnt -gt 20 } 'A 번호+1'

"[1] 다른 항목 B Shift+클릭 → 최대화 → 선택이 그대로인가"
$c1 = Step '항목 B Shift+클릭' { [Drv]::Click(8.5, $true) } { param($cnt) $cnt -gt 1 -and $cnt -le 2000 } '2~2,000'
[Drv]::Show($hwnd, 3); Start-Sleep -Milliseconds 1500; [Drv]::Init($hwnd); Start-Sleep -Milliseconds 300
$now = Parse ([Drv]::FooterText())
$okKeep = $now -eq $c1
if (-not $okKeep) { $script:fail++ }
Write-Host ("  [{0}] 최대화 뒤 선택 개수 {1:N0} (기대: {2:N0})" -f $(if ($okKeep) { '정상' } else { '실패' }), $now, $c1)

"[2] 최대화한 상태에서 다른 항목 C Shift+클릭 → 시작점이 A인가"
$c2 = Step '항목 C Shift+클릭' { [Drv]::Click(15.5, $true) } { param($cnt) $cnt -gt 1 } '2 이상'
$h1 = Step 'Shift+Home (시작점이 A인가?)' { [Drv]::Press(0x24, $true) } { param($cnt) $cnt -eq $h0 } "$h0"

"[3] 원래 크기로 되돌린 뒤 다시 Shift+클릭 → 시작점이 A인가"
[Drv]::Show($hwnd, 9); Start-Sleep -Milliseconds 1500; [Drv]::Init($hwnd); Start-Sleep -Milliseconds 300
Write-Host ("    (되돌린 뒤 선택 {0:N0}개 · 기대 {1:N0} / 초점 {2} / 하단 '{3}' / 정렬 {4})" -f (Parse ([Drv]::FooterText())), $h1, [Drv]::FocusName(), [Drv]::FooterText(), $(try { $j = Get-Content (Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json') -Raw | ConvertFrom-Json; "$($j.SortColumn)/$($j.SortAscending)" } catch { '?' }))
$x = Step '항목 D Shift+클릭' { [Drv]::Click(6.5, $true) } { param($cnt) $cnt -gt 1 } '2 이상'
$h2 = Step 'Shift+Home (시작점이 A인가?)' { [Drv]::Press(0x24, $true) } { param($cnt) $cnt -eq $h0 } "$h0"

"[정리] Esc 로 선택 해제"
[Drv]::Press(0x1B, $false); Start-Sleep -Milliseconds 500
if ($wasMax) { [Drv]::Show($hwnd, 3) }

""
if ($script:fail -eq 0) { "판정: 정상 - 최대화 · 복원 뒤에도 범위 시작점이 처음 클릭한 항목 A로 남는다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
