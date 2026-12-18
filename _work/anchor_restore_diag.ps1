param([int]$Runs = 10)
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
function Count([string]$prev, [int]$ms = 2500) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $t = [Drv]::FooterText()
    while ($sw.ElapsedMilliseconds -lt $ms -and ($t -eq $prev -or $t -notmatch '선택')) { Start-Sleep -Milliseconds 15; $t = [Drv]::FooterText() }
    Start-Sleep -Milliseconds 150
    return Parse ([Drv]::FooterText())
}
function Act([scriptblock]$a) { $p = [Drv]::FooterText(); & $a; return Count $p }
function ShiftHome { return Act { [Drv]::Press(0x24, $true) } }

">>> 앱에서 n 으로 검색해 둔다 (수정 날짜 오름차순). 창은 최대화하지 않은 상태로 둔다. 관리자 터미널"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (1회 약 12초, $Runs 회)"
">>> maximize_anchor_check 의 [3] 과 같은 순서를 되풀이하고, 복원 직후 0.5초 · 2초에 Shift+Home 으로 시작점을 읽는다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
if ([Drv]::Maximized($hwnd)) { [Drv]::Show($hwnd, 9); Start-Sleep -Milliseconds 1200; [Drv]::Init($hwnd) }
$f0 = [Drv]::FooterText()
if ($f0 -notmatch '개 결과' -or (Parse $f0) -lt 1000) { "결과 목록이 없다 (하단 '$f0') → 앱에서 n 으로 검색한 뒤 다시 실행"; return }
"하단 '$f0'"
$bad = 0
for ($k = 1; $k -le $Runs; $k++) {
    [Drv]::Click(0.5, $false); Start-Sleep -Milliseconds 300
    [Drv]::Press(0x24, $false); Start-Sleep -Milliseconds 400
    [Drv]::Wheel(30); Start-Sleep -Milliseconds 500
    $a1 = Act { [Drv]::Click(3.5, $false) }
    $h0 = ShiftHome
    $b = Act { [Drv]::Click(8.5, $true) }
    [Drv]::Show($hwnd, 3); Start-Sleep -Milliseconds 1500; [Drv]::Init($hwnd); Start-Sleep -Milliseconds 300
    $c = Act { [Drv]::Click(15.5, $true) }
    $hMax = ShiftHome
    [Drv]::Show($hwnd, 9); Start-Sleep -Milliseconds 500; [Drv]::Init($hwnd)
    $hA = ShiftHome
    Start-Sleep -Milliseconds 1500
    $hB = ShiftHome
    if ($a1 -ne 1) { "{0,2}회: 항목 A 클릭 뒤 선택 {1}개 (기대 1) → 이 회차는 건너뜀 (하단 '{2}')" -f $k, $a1, [Drv]::FooterText(); continue }
    $ok = $hMax -eq $h0 -and $hA -eq $h0 -and $hB -eq $h0
    if (-not $ok) { $bad++ }
    "{0,2}회: 시작점 A 번호+1 = {1} / 최대화 뒤 {2} / 복원 0.5초 뒤 {3} / 2초 뒤 {4}  (B {5}개, C {6}개) {7}" -f $k, $h0, $hMax, $hA, $hB, $b, $c, $(if ($ok) { '' } else { '← 시작점 바뀜' })
}
[Drv]::Press(0x1B, $false)
""
"결과: $Runs 번 중 시작점이 바뀐 번 $bad"
"  (바뀐 번은 그 값이 시작점 번호+1 이다. 최대화 상태에서 C Shift+클릭 → Shift+Home 으로 위에 더한 줄이 선택 목록 끝에 붙으므로,"
"   시작점을 잃으면 WPF는 선택 목록의 마지막 항목을 시작점으로 쓴다)"
