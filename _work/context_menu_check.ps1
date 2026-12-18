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

    public static void RightAt(int x, int y)
    {
        SetCursorPos(x, y);
        Wait(40);
        mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero);
    }

    public static void LeftAt(int x, int y)
    {
        SetCursorPos(x, y);
        Wait(40);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    }

    public static void RightSlot(int k)
    {
        RightAt((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + RowH * (k + 0.5)));
    }

    static AutomationElement Deep(AutomationElement e, ControlType want, int depth)
    {
        if (depth > 4 || e == null) return null;
        try { if (e.Current.ControlType == want) return e; } catch { return null; }
        var w = TreeWalker.RawViewWalker;
        var c = w.GetFirstChild(e);
        while (c != null)
        {
            var r = Deep(c, want, depth + 1);
            if (r != null) return r;
            c = w.GetNextSibling(c);
        }
        return null;
    }

    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll", EntryPoint = "GetWindowThreadProcessId")] static extern uint WinPid(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);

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

    public static string Describe(IntPtr h)
    {
        var sb = new System.Text.StringBuilder(256);
        GetClassName(h, sb, 256);
        RECT r;
        GetWindowRect(h, out r);
        string kind = "";
        try { var e = AutomationElement.FromHandle(h); var m = Deep(e, ControlType.Menu, 0); kind = m != null ? " 메뉴" : " (" + e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ")"; } catch { }
        return sb.ToString() + " " + (r.R - r.L) + "x" + (r.B - r.T) + kind;
    }

    public static string PopupList(int pid, IntPtr main)
    {
        var a = new List<string>();
        foreach (var h in Popups(pid, main)) a.Add(Describe(h));
        return a.Count == 0 ? "없음" : string.Join(" / ", a);
    }

    public static AutomationElement FindMenu(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            if (Cls(h) == "#32770") continue;
            try
            {
                var m = Deep(AutomationElement.FromHandle(h), ControlType.Menu, 0);
                if (m != null) return m;
            }
            catch { }
        }
        return null;
    }

    public static AutomationElement WaitMenu(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms)
        {
            var m = FindMenu(pid, main);
            if (m != null) return m;
            Wait(50);
        }
        return null;
    }

    public static bool ClickMenuItem(AutomationElement menu, string name)
    {
        var w = TreeWalker.RawViewWalker;
        var stack = new Stack<AutomationElement>();
        stack.Push(menu);
        while (stack.Count > 0)
        {
            var e = stack.Pop();
            try
            {
                if (e.Current.ControlType == ControlType.MenuItem && e.Current.Name == name)
                {
                    var r = e.Current.BoundingRectangle;
                    if (r.IsEmpty) return false;
                    LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
                    return true;
                }
            }
            catch { }
            var c = w.GetFirstChild(e);
            while (c != null) { stack.Push(c); c = w.GetNextSibling(c); }
        }
        return false;
    }

    static string Cls(IntPtr h)
    {
        var sb = new System.Text.StringBuilder(256);
        GetClassName(h, sb, 256);
        return sb.ToString();
    }

    public static List<IntPtr> Dialogs(int pid, IntPtr main)
    {
        var res = new List<IntPtr>();
        foreach (var h in Popups(pid, main)) if (Cls(h) == "#32770") res.Add(h);
        return res;
    }

    public static AutomationElement WaitDialog(int pid, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms)
        {
            foreach (var h in Dialogs(pid, IntPtr.Zero))
            {
                try { return AutomationElement.FromHandle(h); } catch { }
            }
            Wait(100);
        }
        return null;
    }

    public static int CloseDialogs(int pid)
    {
        int n = 0;
        foreach (var h in Dialogs(pid, IntPtr.Zero)) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); n++; }
        if (n > 0) Wait(800);
        return n;
    }

    static AutomationElement ById(AutomationElement root, string id)
    {
        try { return root.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { return null; }
    }

    public static string SaveAs(AutomationElement dlg, string path)
    {
        AutomationElement edit = null;
        try
        {
            var all = dlg.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "1001"));
            foreach (AutomationElement e in all) { if (e.Current.ControlType == ControlType.Edit) { edit = e; break; } }
        }
        catch { }
        if (edit == null) return "파일 이름 칸을 찾지 못함";
        try { edit.SetFocus(); } catch { return "파일 이름 칸에 초점을 두지 못함"; }
        Wait(200);
        Key(0x11, true); Key(0x41, true); Key(0x41, false); Key(0x11, false);
        Wait(100);
        Key(0x11, true); Key(0x56, true); Key(0x56, false); Key(0x11, false);
        Wait(300);
        string now = "";
        try { now = ((ValuePattern)edit.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { }
        if (!string.Equals(now, path, StringComparison.OrdinalIgnoreCase)) return "파일 이름 칸에 경로가 들어가지 않음 ('" + now + "')";
        Press(0x0D, false);
        return null;
    }

    public static System.Windows.Rect ScrollBarRect()
    {
        var sb = Deep(ListEl, ControlType.ScrollBar, 0);
        if (sb == null) return System.Windows.Rect.Empty;
        try { return sb.Current.BoundingRectangle; } catch { return System.Windows.Rect.Empty; }
    }

    public static string[] RowNames()
    {
        var items = new List<KeyValuePair<double, string>>();
        try
        {
            var all = ListEl.FindAll(TreeScope.Children, Condition.TrueCondition);
            foreach (AutomationElement it in all)
            {
                if (it.Current.ControlType != ControlType.ListItem) continue;
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty) continue;
                string name = null;
                var w = TreeWalker.RawViewWalker;
                var st = new Stack<AutomationElement>();
                st.Push(it);
                while (st.Count > 0 && name == null)
                {
                    var e = st.Pop();
                    try { if (e.Current.ControlType == ControlType.Text && e.Current.Name.IndexOf("ctxchk_", StringComparison.OrdinalIgnoreCase) >= 0 && e.Current.Name.IndexOf('\\') < 0) name = e.Current.Name; } catch { }
                    var c = w.GetFirstChild(e);
                    while (c != null) { st.Push(c); c = w.GetNextSibling(c); }
                }
                items.Add(new KeyValuePair<double, string>(r.Top, name ?? ""));
            }
        }
        catch { }
        items.Sort((a, b) => a.Key.CompareTo(b.Key));
        var res = new List<string>();
        foreach (var kv in items) res.Add(kv.Value);
        return res.ToArray();
    }
}
'@

function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '선택') { return 0 }; return (Num $t) }

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" }
}
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle())
}

$pid0 = $p.Id

function CloseMenu {
    if ([Drv]::FindMenu($pid0, $hwnd)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(300) }
}

function Search([string]$q, [scriptblock]$done) {
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000) {
        [Drv]::Wait(200)
        $t = [Drv]::FooterText()
        if ($t -match '결과' -and (& $done (Num $t))) { [Drv]::Wait(500); return $true }
    }
    return $false
}

function NoticeWait {
    $t = [Drv]::FooterText()
    Write-Host "    (하단 알림 '$t' 이 8초 뒤 사라질 때까지 기다림)"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::FooterText() -eq $t) { [Drv]::Wait(100) }
    [Drv]::Wait(300)
}

function SelectOnly([int[]]$slots) {
    [void][Drv]::ScrollTop(); [Drv]::Wait(300)
    [Drv]::ClickSlot($slots[0], $false); [Drv]::Wait([Drv]::ClickGap)
    for ($i = 1; $i -lt $slots.Count; $i++) { [Drv]::ClickSlot($slots[$i], $true); [Drv]::Wait([Drv]::ClickGap) }
    return (SelCount)
}

$dir = 'D:\HdrTracer_ctx_test'
$names = 1..4 | ForEach-Object { "ctxchk_$_.txt" }
$csv = Join-Path $env:TEMP 'hdr_ctx_export.csv'
$Empty = 8

">>> 앱을 켜 둔다 (검색어는 무엇이든 된다). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 1분)"
">>> $dir 에 시험 파일 4개를 만들고 'ctxchk_' 로 검색한 뒤, 끝나면 지우고 원래 검색어로 되돌린다"
">>> 내보내기 파일은 $csv 에 저장했다가 지운다. 클립보드 내용이 바뀐다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or -not [Drv]::ListEl -or -not [Drv]::SearchEl) { "앱의 하단 문구 · 결과 목록 · 검색창을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
$orig = [Drv]::GetSearch()
if (-not $orig) { $orig = 'n' }
if ([Drv]::SlotCount -lt 10) { "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 → 창을 키우고 다시 실행"; return }

New-Item -ItemType Directory -Path $dir -Force | Out-Null
foreach ($n in $names) { Set-Content -LiteralPath (Join-Path $dir $n) -Value $n -Encoding UTF8 }
Start-Sleep -Seconds 2
if (-not (Search 'ctxchk_' { param($c) $c -eq 4 })) { Tool "'ctxchk_' 검색 결과가 4개가 되지 않음"; $skip = $true } else { $skip = $false }
if (-not $skip) {
    "검색: 'ctxchk_' → 4개 결과 (빈 곳 = 목록 $($Empty + 1)번째 줄 자리)"

    "[0] 확인 방법 점검: 선택한 행 위 우클릭 → 메뉴가 잡히는가"
    $c = SelectOnly @(0)
    [Drv]::RightSlot(0)
    $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
    if ($m) { "  메뉴 감지 정상" } else { Tool ("행 위 우클릭에서도 메뉴를 잡지 못함 (앱의 다른 창: {0})" -f [Drv]::PopupList($pid0, $hwnd)) }
    CloseMenu
    [Drv]::Park()

    "[1] 하나 선택 → 빈 곳 우클릭 → 경로 복사"
    Set-Clipboard -Value '__hdr_ctx_check__'
    $c = SelectOnly @(1)
    $rowNames = [Drv]::RowNames()
    $want = if ($rowNames.Count -ge 2 -and $rowNames[1]) { Join-Path $dir $rowNames[1] } else { $null }
    if ($c -ne 1) { Tool "선택이 1개가 아님 ($c)" }
    else {
        [Drv]::RightSlot($Empty)
        $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
        Mark ($null -ne $m) ("빈 곳 우클릭 → 메뉴 {0} (기대: 뜬다)" -f $(if ($m) { '뜸' } else { '안 뜸, 앱의 다른 창: ' + [Drv]::PopupList($pid0, $hwnd) }))
        if ($m) {
            if (-not [Drv]::ClickMenuItem($m, '경로 복사')) { Tool "메뉴에서 '경로 복사'를 찾지 못함"; CloseMenu }
            else {
                [Drv]::Wait(600)
                $clip = (Get-Clipboard -Raw)
                if ($clip) { $clip = $clip.TrimEnd("`r", "`n") }
                if ($want) {
                    Mark ($clip -eq $want) ("클립보드: '{0}' (기대: 선택한 2번째 줄 '{1}')" -f $clip, $want)
                    NoticeWait
                } else {
                    $ok = $names | Where-Object { (Join-Path $dir $_) -eq $clip }
                    Mark ($null -ne $ok) ("클립보드: '{0}' (기대: 시험 파일 중 하나의 전체 경로, 줄 이름을 읽지 못해 어느 것인지는 확인 못함)" -f $clip)
                    NoticeWait
                }
            }
        }
    }

    "[2] 여러 개 선택 → 빈 곳 우클릭 → 선택 항목 내보내기"
    if (Test-Path -LiteralPath $csv) { Remove-Item -LiteralPath $csv -Force }
    $c = SelectOnly @(0, 2, 3)
    $rowNames = [Drv]::RowNames()
    if ($c -ne 3) { Tool "선택이 3개가 아님 ($c)" }
    else {
        [Drv]::RightSlot($Empty)
        $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
        Mark ($null -ne $m) ("빈 곳 우클릭 → 메뉴 {0} (기대: 뜬다)" -f $(if ($m) { '뜸' } else { '안 뜸, 앱의 다른 창: ' + [Drv]::PopupList($pid0, $hwnd) }))
        if ($m) {
            if (-not [Drv]::ClickMenuItem($m, '선택 항목 내보내기')) { Tool "메뉴에서 '선택 항목 내보내기'를 찾지 못함"; CloseMenu }
            else {
                $dlg = [Drv]::WaitDialog($pid0, 5000)
                if (-not $dlg) { Tool '저장 창이 뜨지 않음'; [void][Drv]::CloseDialogs($pid0) }
                else {
                    Set-Clipboard -Value $csv
                    $err = [Drv]::SaveAs($dlg, $csv)
                    if ($err) { Tool "저장 창: $err"; [void][Drv]::CloseDialogs($pid0) }
                    else {
                        $sw = [Diagnostics.Stopwatch]::StartNew()
                        while ($sw.ElapsedMilliseconds -lt 5000 -and -not (Test-Path -LiteralPath $csv)) { [Drv]::Wait(100) }
                        [Drv]::Wait(500)
                        if (-not (Test-Path -LiteralPath $csv)) { Mark $false '내보내기 파일이 저장되지 않음' }
                        else {
                            $lines = @(Get-Content -LiteralPath $csv -Encoding UTF8 | Where-Object { $_ -ne '' })
                            $rows = @($lines | Select-Object -Skip 1)
                            $got = @($rows | ForEach-Object { ($_ -split ',')[0] })
                            Mark ($rows.Count -eq 3) ("저장된 행 {0}개 (기대: 선택 개수 3개)" -f $rows.Count)
                            NoticeWait
                            $exp = @(0, 2, 3 | ForEach-Object { if ($rowNames.Count -gt $_) { $rowNames[$_] } })
                            if (($exp | Where-Object { $_ }).Count -eq 3) {
                                $same = (($got | Sort-Object) -join '|') -eq (($exp | Sort-Object) -join '|')
                                Mark $same ("저장된 이름: {0} (기대: 선택한 {1})" -f ($got -join ', '), ($exp -join ', '))
                            } else {
                                Write-Host ("    저장된 이름: {0} (줄 이름을 읽지 못해 이름 대조는 건너뜀)" -f ($got -join ', '))
                            }
                        }
                    }
                }
            }
        }
    }

        if ([Drv]::CloseDialogs($pid0) -gt 0) { Tool '저장 창이 남아 있어 닫음' }
    [void][Drv]::Fg($hwnd)

    "[3] 선택이 없을 때 빈 곳 우클릭"
    $c = SelectOnly @(1)
    [Drv]::ClickSlot(1, $true); [Drv]::Wait(500)
    if ((SelCount) -ne 0) { Tool "선택이 해제되지 않음 ($(SelCount))" }
    else {
        [Drv]::RightSlot($Empty)
        $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
        Mark ($null -eq $m) ("선택 0개에서 빈 곳 우클릭 → 메뉴 {0} (기대: 안 뜬다)" -f $(if ($m) { '뜸' } else { '안 뜸' }))
        CloseMenu
    }
}

"[4] 스크롤바 우클릭 (원래 검색어 '$orig' 로 되돌린 뒤, 선택이 있는 상태와 없는 상태)"
if (-not (Search $orig { param($c) $c -gt 30 })) { Tool "원래 검색어 '$orig' 결과가 스크롤바가 생길 만큼 많지 않음" }
else {
    $sb = [Drv]::ScrollBarRect()
    if ($sb.IsEmpty -or $sb.Width -le 0) {
        $sb = New-Object System.Windows.Rect(([Drv]::ListLeft + [Drv]::ListWidth - 11 * [Drv]::Scale), [Drv]::ListTop, (11 * [Drv]::Scale), [Drv]::ListHeight)
        "  (스크롤바 위치는 목록 오른쪽 끝 11px 폭으로 계산)"
    }
    if ($true) {
        $x = [int]($sb.Left + $sb.Width / 2)
        foreach ($case in @('선택 있음', '선택 없음')) {
            $c = SelectOnly @(1)
            if ($case -eq '선택 없음') { [Drv]::ClickSlot(1, $true); [Drv]::Wait(500) }
            foreach ($pos in @(@('막대(위쪽)', 0.05), @('빈 칸(아래쪽)', 0.8))) {
                [Drv]::RightAt($x, [int]($sb.Top + $sb.Height * $pos[1]))
                $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
                Mark ($null -eq $m) ("{0} · 스크롤바 {1} 우클릭 → 메뉴 {2} (기대: 안 뜬다)" -f $case, $pos[0], $(if ($m) { '뜸' } else { '안 뜸' }))
                CloseMenu
                [Drv]::Park()
            }
        }
    }
}

"[정리] 시험 파일 · 내보내기 파일 지우기"
$cut = (Get-Date).AddMinutes(-30)
$places = @([Environment]::GetFolderPath('MyDocuments'), [Environment]::GetFolderPath('Desktop'), (Join-Path $env:USERPROFILE 'Downloads'), $env:USERPROFILE, $env:TEMP, 'D:\', 'D:\VSCWorkSpace\HdrTracer_C#', 'D:\VSCWorkSpace\HdrTracer_C#\_work')
foreach ($pl in $places) {
    if (-not (Test-Path -LiteralPath $pl)) { continue }
    Get-ChildItem -LiteralPath $pl -Filter 'HdrTracer_*.csv' -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $cut } | ForEach-Object {
        $txt = Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
        if ($txt -match 'ctxchk_') { "  스크립트가 이전 실행에서 기본 이름으로 저장한 내보내기 파일을 지움: $($_.FullName)"; Remove-Item -LiteralPath $_.FullName -Force }
    }
}
[void][Drv]::CloseDialogs($pid0)
CloseMenu
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
if ([Drv]::GetSearch() -ne $orig) { [void](Search $orig { param($c) $c -ge 0 }) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 빈 곳 메뉴의 경로 복사 · 내보내기가 선택 항목대로 되고, 선택이 없을 때와 스크롤바에서는 메뉴가 뜨지 않는다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
