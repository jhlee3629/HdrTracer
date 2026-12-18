param([int]$Sec = 60)

$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, WindowsBase, System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;
using System.Windows.Forms;

public static class Drv
{
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool BringWindowToTop(IntPtr h);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr pid);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool AttachThreadInput(uint a, uint b, bool attach);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr extra);
    [DllImport("user32.dll")] static extern uint GetDoubleClickTime();
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(Point p);
    [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, System.Text.StringBuilder s, int n);

    public static AutomationElement Footer, ListEl, SearchEl;
    public static double ListLeft, ListTop, ListWidth, ListHeight, Scale;
    public static int ClickGap;
    static Form other;
    static TextBox otherBox;

    public static void Init(IntPtr hwnd)
    {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        Scale = GetDpiForWindow(hwnd) / 96.0;
        if (Scale <= 0) Scale = 1;
        ClickGap = (int)GetDoubleClickTime() + 300;
        var root = AutomationElement.FromHandle(hwnd);
        Footer = Find(root, "FooterText");
        SearchEl = Find(root, "SearchBox");
        ListEl = Find(root, "ResultsList");
        if (ListEl != null)
        {
            var r = ListEl.Current.BoundingRectangle;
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

    public static string GetSearch()
    {
        try { return ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { return null; }
    }

    public static bool SetSearch(string v)
    {
        try
        {
            ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v);
            Wait(100);
            SearchEl.SetFocus();
            Wait(150);
            Press(0x0D, false);
            return true;
        }
        catch { return false; }
    }

    public static string FgTitle()
    {
        var sb = new System.Text.StringBuilder(256);
        GetWindowText(GetForegroundWindow(), sb, 256);
        return sb.ToString();
    }

    public static void Wait(int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms)
        {
            Application.DoEvents();
            Thread.Sleep(15);
        }
    }

    public static bool Fg(IntPtr h)
    {
        IntPtr fg = GetForegroundWindow();
        uint fgT = GetWindowThreadProcessId(fg, IntPtr.Zero);
        uint me = GetCurrentThreadId();
        bool att = fgT != 0 && fgT != me && AttachThreadInput(me, fgT, true);
        if (IsIconic(h)) ShowWindow(h, 9);
        BringWindowToTop(h);
        SetForegroundWindow(h);
        if (att) AttachThreadInput(me, fgT, false);
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 2000 && (GetForegroundWindow() != h || IsIconic(h))) Wait(30);
        return GetForegroundWindow() == h && !IsIconic(h);
    }

    public static bool Minimize(IntPtr h)
    {
        PostMessage(h, 0x0112, new IntPtr(0xF020), IntPtr.Zero);
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 2000 && !IsIconic(h)) Wait(30);
        return IsIconic(h);
    }

    public static IntPtr OpenOther()
    {
        other = new Form();
        other.Text = "HdrTracer 확인용 다른 앱 (자동으로 닫힘)";
        other.StartPosition = FormStartPosition.Manual;
        other.Location = new Point((int)ListLeft + 40, (int)ListTop + 40);
        other.Size = new Size(520, 320);
        otherBox = new TextBox();
        otherBox.Multiline = true;
        otherBox.Dock = DockStyle.Fill;
        other.Controls.Add(otherBox);
        other.Show();
        Wait(300);
        return other.Handle;
    }

    public static void CloseOther()
    {
        if (other != null) { other.Close(); other.Dispose(); other = null; }
    }

    static bool OtherActive()
    {
        return other != null && GetForegroundWindow() == other.Handle;
    }

    static void TypeChar(byte vk)
    {
        keybd_event(vk, 0, 0, UIntPtr.Zero);
        keybd_event(vk, 0, 2, UIntPtr.Zero);
    }

    public static int Work(int sec)
    {
        var sw = Stopwatch.StartNew();
        long next = 0;
        int step = 0, typed = 0;
        byte[] word = { 0x48, 0x44, 0x52, 0x20, 0x54, 0x45, 0x53, 0x54, 0x20 };
        while (sw.ElapsedMilliseconds < sec * 1000L)
        {
            Wait(50);
            if (sw.ElapsedMilliseconds < next || sw.ElapsedMilliseconds > sec * 1000L - 2500) continue;
            next = sw.ElapsedMilliseconds + 2500;
            if (!OtherActive()) continue;
            step++;
            if (step % 3 == 0)
            {
                var r = otherBox.RectangleToScreen(otherBox.ClientRectangle);
                var pt = new Point(r.Left + r.Width / 2, r.Top + r.Height / 2);
                SetCursorPos(pt.X, pt.Y);
                Wait(30);
                if (GetAncestor(WindowFromPoint(pt), 2) == other.Handle)
                {
                    mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
                    mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
                }
                continue;
            }
            foreach (var k in word) { if (!OtherActive()) break; TypeChar(k); Wait(20); typed++; }
            if (otherBox.TextLength > 400) otherBox.Clear();
        }
        Wait(500);
        return typed;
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

    public static void Park()
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.5), (int)(ListTop + ListHeight + 12 * Scale));
        Wait(30);
    }

    public static bool ScrollTop()
    {
        try
        {
            var sp = (ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern);
            sp.SetScrollPercent(ScrollPattern.NoScroll, 0);
            return true;
        }
        catch { return false; }
    }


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
    public static double RowH { get { return 24 * Scale; } }
    public static int SlotCount { get { return (int)(ListHeight / RowH); } }

    public static void ClickSlot(int k, bool ctrl)
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + RowH * (k + 0.5)));
        Wait(30);
        if (ctrl) Key(0x11, true);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        if (ctrl) Key(0x11, false);
        Wait(30);
        Park();
    }

    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint WinPid(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);

    public static List<IntPtr> Popups(int pid, IntPtr main)
    {
        var res = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            uint wp;
            WinPid(h, out wp);
            if (wp == pid && h != main && IsWindowVisible(h)) res.Add(h);
            return true;
        }, IntPtr.Zero);
        return res;
    }

    public static double[] HistoryRow(int pid, IntPtr main, string text)
    {
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var list = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (list == null) continue;
                var items = list.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
                foreach (AutomationElement it in items)
                {
                    bool hit = false;
                    var texts = it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text));
                    foreach (AutomationElement t in texts) { var n = t.Current.Name; if (n != null && (n.Trim() == text || n.EndsWith(" " + text))) { hit = true; break; } }
                    if (!hit) continue;
                    var btns = it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button));
                    var rects = new List<System.Windows.Rect>();
                    foreach (AutomationElement b in btns) rects.Add(b.Current.BoundingRectangle);
                    rects.Sort((x, y) => x.Left.CompareTo(y.Left));
                    if (rects.Count < 2) return null;
                    var r = it.Current.BoundingRectangle;
                    return new double[] { r.Left, r.Top, r.Right, r.Bottom, rects[0].Left, rects[0].Top, rects[0].Right, rects[0].Bottom, rects[1].Left, rects[1].Top, rects[1].Right, rects[1].Bottom };
                }
            }
            catch { }
        }
        return null;
    }

    public static bool HistoryOpen(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            try { if (AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList")) != null) return true; } catch { }
        }
        return false;
    }

    public static void LeftAt(int x, int y)
    {
        SetCursorPos(x, y);
        Wait(40);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    }

    public static void ClickSearchBox()
    {
        try { var r = SearchEl.Current.BoundingRectangle; if (!r.IsEmpty) LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); } catch { }
    }

    public static bool SetText(string v)
    {
        try { ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v); return true; } catch { return false; }
    }

    public static int[] Lit()
    {
        int w = (int)ListWidth, h = (int)ListHeight;
        var res = new List<int>();
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp))
                g.CopyFromScreen((int)ListLeft, (int)ListTop, 0, 0, new Size(w, h));
            for (int k = 0; k < SlotCount; k++)
            {
                int cy = (int)(RowH * (k + 0.5));
                int hit = 0, all = 0;
                for (int dx = 5; dx <= 7; dx++)
                    for (int dy = -4; dy <= 4; dy += 2)
                    {
                        int x = (int)(dx * Scale), y = cy + (int)(dy * Scale);
                        if (x < 0 || y < 0 || x >= w || y >= h) continue;
                        all++;
                        var c = bmp.GetPixel(x, y);
                        if (Math.Abs(c.R - 0x09) <= 12 && Math.Abs(c.G - 0x47) <= 12 && Math.Abs(c.B - 0x71) <= 12) hit++;
                    }
                if (all > 0 && hit * 10 >= all * 6) res.Add(k);
            }
        }
        return res.ToArray();
    }
}
'@

function SelCount {
    $t = [Drv]::FooterText()
    if (-not $t -or $t -notmatch '선택') { return 0 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}

$script:fail = 0
$script:tool = 0
$script:items = @{}

function Mark([string]$item, [bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" }
    else { $script:fail++; $script:items[$item] = 1; Write-Host "  [실패] $msg" }
}

function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle())
}

function Lit { [Drv]::Park(); [Drv]::Wait(150); return ,([Drv]::Lit()) }
function Show($l) { if ($l.Count) { return (($l | ForEach-Object { $_ + 1 }) -join ', ') + '번째 줄' } else { return '없음' } }

$Slot = 5

function Prep {
    if (-not [Drv]::Fg($hwnd)) { Tool '앱을 앞으로 가져오지 못함'; return $false }
    [Drv]::Wait(300)
    if ([Drv]::GetSearch() -ne $script:want) { Tool "검색어가 '$($script:want)'가 아님"; return $false }
    [void][Drv]::ScrollTop(); [Drv]::Wait(500)
    if ([Drv]::SlotCount -lt 10) { Tool "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 (10개 이상 필요)"; return $false }
    return $true
}

function Away {
    if (-not [Drv]::Minimize($hwnd)) { Tool '앱을 최소화하지 못함'; return $false }
    if (-not [Drv]::Fg($script:otherH)) { Tool '다른 앱 창을 앞으로 가져오지 못함'; return $false }
    Write-Host ("    최소화 → 다른 앱에서 {0}초 작업 중..." -f $Sec)
    $typed = [Drv]::Work($Sec)
    Write-Host ("    다른 앱 입력 {0}회" -f $typed)
    if (-not [Drv]::Fg($hwnd)) { Tool '앱을 복원하지 못함'; return $false }
    [Drv]::Wait(800)
    return $true
}

function KeepAndNext([string]$item, [int]$slot, [string]$when) {
    $l = Lit
    $c = SelCount
    Mark $item ($c -eq 1) ("{0} 선택 개수 {1} (기대: 1)" -f $when, $c)
    Mark $item ($l.Count -eq 1 -and $l[0] -eq $slot) ("{0} 강조: 화면 {1} (기대: {2}번째 줄 하나)" -f $when, (Show $l), ($slot + 1))
    if ($l.Count -ne 1) { return }
    $want = $l[0] + 1
    [Drv]::Press(0x28, $false); [Drv]::Wait(400)
    $l2 = Lit
    $c2 = SelCount
    Mark $item ($c2 -eq 1 -and $l2.Count -eq 1 -and $l2[0] -eq $want) ("↓ 뒤: 선택 {0}개, 강조 {1} (기대: 1개, {2}번째 줄 = 바로 아래)" -f $c2, (Show $l2), ($want + 1))
}

function ClickOne([int]$k) {
    $f0 = [Drv]::FooterText()
    [Drv]::ClickSlot($k, $false); [Drv]::Wait(500)
    if ((SelCount) -eq 1) { return $true }
    $f1 = [Drv]::FooterText()
    if ($f1 -eq $f0) { return $false }
    Write-Host ("    (클릭한 순간 자동 재검색이 목록을 바꿈: 하단 '{0}' → '{1}' → 2초 뒤 다시 클릭)" -f $f0, $f1)
    [Drv]::Wait(2000)
    [Drv]::ClickSlot($k, $false); [Drv]::Wait(500)
    return ((SelCount) -eq 1)
}

function Item1([string]$label) {
    Write-Host "[1$label] 하나 클릭 → 최소화 → 다른 앱 작업 → 복원 → ↓"
    if (-not (Prep)) { return }
    if (-not (ClickOne $Slot)) { Tool '클릭 뒤 선택이 1개가 아님'; return }
    if (-not (Away)) { return }
    KeepAndNext "1$label" $Slot '복원 뒤'
}

function Item2 {
    Write-Host "[2] 하나 클릭 → ↓ → 최소화 → 다른 앱 작업 → 복원 → ↓"
    if (-not (Prep)) { return }
    if (-not (ClickOne $Slot)) { Tool '클릭 뒤 선택이 1개가 아님'; return }
    [Drv]::Press(0x28, $false); [Drv]::Wait(400)
    $l = Lit
    if ((SelCount) -ne 1 -or $l.Count -ne 1 -or $l[0] -ne $Slot + 1) { Mark '2' $false ("첫 ↓ 뒤 강조가 바로 아래 줄이 아님 ({0})" -f (Show $l)); return }
    if (-not (Away)) { return }
    KeepAndNext '2' ($Slot + 1) '복원 뒤'
}

function Item3 {
    Write-Host ("[3] 하나 클릭 → 앱을 켜 둔 채 {0}초 → ↓" -f $Sec)
    if (-not (Prep)) { return }
    if (-not (ClickOne $Slot)) { Tool '클릭 뒤 선택이 1개가 아님'; return }
    Write-Host ("    {0}초 기다리는 중..." -f $Sec)
    [Drv]::Wait($Sec * 1000)
    if ([Drv]::GetForegroundWindow() -ne $hwnd) { Tool '기다리는 동안 앱이 맨 앞에서 벗어남'; return }
    KeepAndNext '3' $Slot "${Sec}초 뒤"
}

function Item4 {
    Write-Host "[4] 클릭 → 그 행 Ctrl+클릭(선택 해제) → 최소화 → 다른 앱 작업 → 복원 → ↓"
    if (-not (Prep)) { return }
    [Drv]::ClickSlot($Slot, $false); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ClickSlot($Slot, $true); [Drv]::Wait(500)
    if ((SelCount) -ne 0 -or (Lit).Count -ne 0) { Tool 'Ctrl+클릭 뒤 선택이 해제되지 않음'; return }
    if (-not (Away)) { return }
    Write-Host ("    (복원 뒤 초점: {0})" -f [Drv]::FocusName())
    $l = Lit
    $c = SelCount
    Mark '4' ($c -eq 0) ("복원 뒤 선택 개수 {0} (기대: 0)" -f $c)
    Mark '4' ($l.Count -eq 0) ("복원 뒤 강조: 화면 {0} (기대: 없음)" -f (Show $l))
    [Drv]::Press(0x28, $false); [Drv]::Wait(400)
    $l2 = Lit
    $c2 = SelCount
    [Drv]::Press(0x24, $true); [Drv]::Wait(500)
    $h = SelCount
    Mark '4' ($c2 -eq 1 -and $l2.Count -eq 1 -and $l2[0] -eq 0 -and $h -eq 1) ("↓ 뒤: 선택 {0}개, 강조 {1}, Shift+Home 개수 {2} (기대: 1개, 1번째 줄, 1)" -f $c2, (Show $l2), $h)
}

$tok = 'hdrmrq_'
$dir = 'D:\HdrTracer_mr_test'
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
function Hist {
    for ($i = 0; $i -lt 10; $i++) {
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; $script:histOk = $true; return @($j.SearchHistory | Where-Object { $_ }) } catch { Start-Sleep -Milliseconds 200 }
    }
    $script:histOk = $false
    return @()
}

function Item5 {
    Write-Host "[5] 클릭 → 빈 곳 클릭(선택 해제) → 최소화 → 다른 앱 작업 → 복원 → ↓"
    if (-not (Search $tok)) { Tool "'$tok' 검색 결과가 나오지 않음"; return }
    [Drv]::Wait(500)
    if ([Drv]::FooterText() -notmatch '^4\s*개\s*결과') { Tool "'$tok' 결과가 4개가 아님 ($([Drv]::FooterText()))"; return }
    if (-not (Prep)) { return }
    $e = 6
    if ($e -ge [Drv]::SlotCount) { Tool "목록에 빈 곳이 보이지 않음 (줄 수 $([Drv]::SlotCount))"; return }
    [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
    if ((SelCount) -ne 1) { Tool '2번째 줄 클릭 뒤 선택이 1개가 아님'; return }
    [Drv]::ClickSlot($e, $false); [Drv]::Wait([Drv]::ClickGap)
    $l0 = Lit
    if ((SelCount) -ne 0 -or $l0.Count -ne 0) { Mark '5' $false ("빈 곳 클릭 뒤 선택이 풀리지 않음: 선택 {0}개, 강조 {1}, 하단 '{2}'" -f (SelCount), (Show $l0), [Drv]::FooterText()); return }
    Write-Host ("    (빈 곳 클릭 뒤 하단 '{0}')" -f [Drv]::FooterText())
    if (-not (Away)) { return }
    Write-Host ("    (복원 뒤 초점: {0})" -f [Drv]::FocusName())
    $l = Lit
    $c = SelCount
    Mark '5' ($c -eq 0) ("복원 뒤 선택 개수 {0} (기대: 0)" -f $c)
    Mark '5' ($l.Count -eq 0) ("복원 뒤 강조: 화면 {0} (기대: 없음)" -f (Show $l))
    [Drv]::Press(0x28, $false); [Drv]::Wait(400)
    $l2 = Lit
    $c2 = SelCount
    [Drv]::Press(0x24, $true); [Drv]::Wait(500)
    $h = SelCount
    Mark '5' ($c2 -eq 1 -and $l2.Count -eq 1 -and $l2[0] -eq 0 -and $h -eq 1) ("↓ 뒤: 선택 {0}개, 강조 {1}, Shift+Home 개수 {2} (기대: 1개, 1번째 줄, 1)" -f $c2, (Show $l2), $h)
}

function Search([string]$q) {
    $prevF = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $script:want = $q
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $last = ''; $since = 0
    while ($sw.ElapsedMilliseconds -lt 20000) {
        [Drv]::Wait(200)
        $now = [Drv]::FooterText()
        if ($now -ne $last) { $last = $now; $since = $sw.ElapsedMilliseconds; continue }
        if ($now -ne $prevF -and $now -match '결과' -and $sw.ElapsedMilliseconds - $since -ge 1500) { return $true }
    }
    return $false
}

">>> 앱에서 n 으로 검색해 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 $([math]::Ceiling(($Sec * 6 + 80) / 60))분)"
">>> 확인용 '다른 앱' 창이 잠깐씩 뜨고 그 안에 글자가 입력된다. 끝나면 자동으로 닫힌다"
">>> [5]는 $dir 에 시험 파일 4개를 만들어 '$tok' 로 검색해 목록 아래 빈 곳을 클릭한다. 끝나면 폴더와 그 검색 기록을 지운다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or -not [Drv]::ListEl -or [Drv]::ListHeight -le 0) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
$orig = [Drv]::GetSearch()
$script:want = $orig
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$addQ = @('*.txt', $tok | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $addQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($addQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $addQ.Count - 10)개 지우고 다시 실행"; return }
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
1..4 | ForEach-Object { [IO.File]::WriteAllText((Join-Path $dir ("{0}{1}.txt" -f $tok, $_)), 'x') }
"검색어: '$orig' / 하단: '$([Drv]::FooterText())' / 목록 줄 수 $([Drv]::SlotCount)"
$script:otherH = [Drv]::OpenOther()
[void][Drv]::Fg($hwnd)

Item1 ''
if ($null -ne $orig) {
    if (Search '*.txt') { Item1 ' (*.txt)' } else { Tool '*.txt 검색 결과가 나오지 않음' }
    if (-not (Search $orig)) { Tool "원래 검색어 '$orig'로 되돌리지 못함" }
} else { Tool '검색창을 찾지 못해 *.txt 확인을 건너뜀' }
Item2
Item3
Item4
Item5

"[정리] 확인용 창 닫기 · 시험 폴더 지우기 · '$tok' 검색 기록 지우기 · 검색어 되돌림"
[void][Drv]::Fg($hwnd)
[Drv]::CloseOther()
[void][Drv]::Fg($hwnd)
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
if ((Hist) -contains $tok -and $h0 -notcontains $tok) {
    [void][Drv]::SetText(''); [Drv]::Wait(400)
    if (-not [Drv]::HistoryOpen($p.Id, $hwnd)) { [Drv]::ClickSearchBox(); [Drv]::Wait(700) }
    $row = $null
    for ($j = 0; $j -lt 10 -and -not $row; $j++) { $row = [Drv]::HistoryRow($p.Id, $hwnd, $tok); if (-not $row) { [Drv]::Wait(200) } }
    if ($row) { [Drv]::LeftAt([int](($row[8] + $row[10]) / 2), [int](($row[9] + $row[11]) / 2)); [Drv]::Wait(900) }
    if ([Drv]::HistoryOpen($p.Id, $hwnd)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(300) }
    [Drv]::Park()
}
if ($null -ne $orig -and [Drv]::GetSearch() -ne $orig) { if (-not (Search $orig)) { Tool "원래 검색어 '$orig'로 되돌리지 못함" } }
$h9 = Hist
$left = (Hist) -contains $tok -and $h0 -notcontains $tok
if ($left) { Tool "검색 기록에서 '$tok' 를 지우지 못함 → 손으로 지운다" }
"  지금 검색어 '$([Drv]::GetSearch())' / 시험 폴더 남음 $(Test-Path -LiteralPath $dir) / 검색 기록에 '$tok' 남음 $left"

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 다섯 항목 모두 최소화 · 복원 · 대기 뒤 선택 · 강조 · ↓ 이동이 맞다" }
else { "판정: 실패 $($script:fail)곳 (항목 $((@($script:items.Keys) | Sort-Object) -join ', ')) - 이 출력을 보내 주세요" }
