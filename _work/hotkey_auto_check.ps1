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

    public static void CtrlShift(byte vk)
    {
        Key(0x11, true); Key(0x10, true);
        Key(vk, true); Key(vk, false);
        Key(0x10, false); Key(0x11, false);
    }

    public static void Ctrl(byte vk)
    {
        Key(0x11, true);
        Key(vk, true); Key(vk, false);
        Key(0x11, false);
    }

    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr h, int id);
    delegate void WinEventProc(IntPtr hook, uint ev, IntPtr hwnd, int obj, int child, uint thread, uint time);
    [DllImport("user32.dll")] static extern IntPtr SetWinEventHook(uint min, uint max, IntPtr mod, WinEventProc proc, uint pid, uint tid, uint flags);
    [DllImport("user32.dll")] static extern bool UnhookWinEvent(IntPtr hook);

    static WinEventProc fgProc;
    static IntPtr fgHook;
    static IntPtr fgTarget;
    public static int FgHits;

    public static void HookFg(IntPtr target)
    {
        fgTarget = target;
        fgProc = (hk, ev, h, o, c, t, tm) => { if (h == fgTarget) FgHits++; };
        fgHook = SetWinEventHook(3, 3, IntPtr.Zero, fgProc, 0, 0, 0);
    }

    public static void UnhookFg() { if (fgHook != IntPtr.Zero) UnhookWinEvent(fgHook); fgHook = IntPtr.Zero; }

    public static bool Grab() { return other != null && RegisterHotKey(other.Handle, 9101, 0x0009, 0x53); }
    public static void Release() { if (other != null) UnregisterHotKey(other.Handle, 9101); }

    public static bool KeyFree()
    {
        if (other == null) return false;
        bool ok = RegisterHotKey(other.Handle, 9102, 0x0009, 0x53);
        if (ok) UnregisterHotKey(other.Handle, 9102);
        return ok;
    }

    public static void WinAltS()
    {
        keybd_event(0x5B, 0, 0, UIntPtr.Zero);
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        keybd_event(0x53, 0, 0, UIntPtr.Zero);
        keybd_event(0x53, 0, 2, UIntPtr.Zero);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
        keybd_event(0x5B, 0, 2, UIntPtr.Zero);
    }

    static AutomationElement ByIdIn(IntPtr h, string id)
    {
        try { return AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { return null; }
    }

    public static IntPtr FindSettings(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            if (Cls(h) == "#32770") continue;
            if (ByIdIn(h, "HotkeyCheckBox") != null) return h;
        }
        return IntPtr.Zero;
    }

    public static IntPtr OpenSettings(int pid, IntPtr main)
    {
        Key(0x11, true); Key(0xBC, true); Key(0xBC, false); Key(0x11, false);
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 4000)
        {
            var h = FindSettings(pid, main);
            if (h != IntPtr.Zero) { Wait(300); return h; }
            Wait(100);
        }
        return IntPtr.Zero;
    }

    public static int HotkeyState(IntPtr h)
    {
        var cb = ByIdIn(h, "HotkeyCheckBox");
        if (cb == null) return -1;
        try { return ((TogglePattern)cb.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On ? 1 : 0; } catch { return -1; }
    }

    public static bool SetHotkey(IntPtr h, bool on)
    {
        var cb = ByIdIn(h, "HotkeyCheckBox");
        if (cb == null) return false;
        try
        {
            var tp = (TogglePattern)cb.GetCurrentPattern(TogglePattern.Pattern);
            for (int i = 0; i < 3 && (tp.Current.ToggleState == ToggleState.On) != on; i++) { tp.Toggle(); Wait(150); }
            return (tp.Current.ToggleState == ToggleState.On) == on;
        }
        catch { return false; }
    }

    public static bool OkSettings(IntPtr h, int pid, IntPtr main)
    {
        var ok = ByIdIn(h, "OkButton");
        if (ok == null) return false;
        try { ((InvokePattern)ok.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { return false; }
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 3000) { if (FindSettings(pid, main) == IntPtr.Zero) { Wait(500); return true; } Wait(100); }
        return false;
    }
}
'@

$script:fail = 0
$script:tool = 0
$script:stop = $false
function Mark([bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" }
}
function Tool([string]$msg) {
    $script:tool++; $script:stop = $true
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 하단 '{0}' / 맨 앞 창 '{1}'" -f [Drv]::FooterText(), [Drv]::FgTitle())
}

$pid0 = $p.Id

function Settings([string]$what, [scriptblock]$change) {
    if ($script:stop) { return $false }
    if (-not [Drv]::Fg($hwnd)) { Tool '앱을 앞으로 가져오지 못함'; return $false }
    [Drv]::Wait(300)
    $h = [Drv]::OpenSettings($pid0, $hwnd)
    if ($h -eq [IntPtr]::Zero) { Tool '설정 창(Ctrl+,)이 열리지 않음'; return $false }
    if ($change) { if (-not (& $change $h)) { Tool '전역 단축키 스위치를 바꾸지 못함'; return $false } }
    $st = [Drv]::HotkeyState($h)
    if (-not [Drv]::OkSettings($h, $pid0, $hwnd)) { Tool '설정 창 확인 단추를 누르지 못함'; return $false }
    Write-Host ("    설정: {0} → 확인 (전역 단축키 {1})" -f $what, $(if ($st -eq 1) { '켜짐' } else { '꺼짐' }))
    return $true
}
function SetOn { param($h) return [Drv]::SetHotkey($h, $true) }
function SetOff { param($h) return [Drv]::SetHotkey($h, $false) }

function PressFromOther([string]$what, [bool]$expectApp) {
    if (-not [Drv]::Fg($script:otherH)) { Tool '다른 앱 창을 앞으로 가져오지 못함'; return }
    [Drv]::Wait(400)
    [Drv]::FgHits = 0
    [Drv]::WinAltS()
    [Drv]::Wait(1500)
    $isApp = [Drv]::GetForegroundWindow() -eq $hwnd
    $hits = [Drv]::FgHits
    if ($expectApp) { Mark ($isApp -and $hits -eq 1) ("{0}: Win+Alt+S → 앱이 맨 앞 {1} / 앱이 앞으로 온 횟수 {2} (기대: 예 / 1)" -f $what, $(if ($isApp) { '예' } else { '아니오' }), $hits) }
    else { Mark (-not $isApp -and $hits -eq 0) ("{0}: Win+Alt+S → 앱이 맨 앞 {1} / 앱이 앞으로 온 횟수 {2} (기대: 아니오 / 0)" -f $what, $(if ($isApp) { '예' } else { '아니오' }), $hits) }
}

function WatchNotice {
    $first = $null; $last = $null; $text = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 15000) {
        $t = [Drv]::FooterText()
        if ($t -and $t -like '*Win+Alt+S*') { if ($null -eq $first) { $first = $sw.ElapsedMilliseconds; $text = $t }; $last = $sw.ElapsedMilliseconds }
        elseif ($null -ne $first) { break }
        [Drv]::Wait(100)
    }
    if ($null -eq $first) { Mark $false '켜기 → 확인 뒤 하단에 등록 실패 문구가 나타나지 않음'; return }
    $sec = [math]::Round(($last - $first) / 1000.0, 1)
    Mark ($sec -ge 6.5 -and $sec -le 9.5) ("하단 등록 실패 문구 '{0}' 약 {1}초 (기대: 약 8초)" -f $text, $sec)
}

function MakeFailed {
    if (-not (Settings '끄기' ${function:SetOff})) { return $false }
    if (-not [Drv]::KeyFree()) { Tool '끈 뒤에도 Win+Alt+S 가 비지 않음 (다른 프로그램이 잡고 있음)'; return $false }
    if (-not [Drv]::Grab()) { Tool '이 스크립트가 Win+Alt+S 를 잡지 못함'; return $false }
    Write-Host '    Win+Alt+S 를 이 스크립트가 잡음'
    if (-not (Settings '켜기' ${function:SetOn})) { [Drv]::Release(); return $false }
    return $true
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 1분 30초)"
">>> 스크립트가 설정 창(Ctrl+,)을 직접 열어 전역 단축키를 끄고 켠다. 끝나면 처음 상태로 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
if (-not [Drv]::Footer) { "앱의 하단 문구를 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
$script:otherH = [Drv]::OpenOther()
[void][Drv]::Fg($hwnd)
[Drv]::HookFg($hwnd)

$h0 = [Drv]::OpenSettings($pid0, $hwnd)
if ($h0 -eq [IntPtr]::Zero) { Tool '설정 창(Ctrl+,)이 열리지 않음' }
else {
    $orig = [Drv]::HotkeyState($h0)
    [void][Drv]::OkSettings($h0, $pid0, $hwnd)
    "처음 상태: 전역 단축키 $(if ($orig -eq 1) { '켜짐' } else { '꺼짐' })"
}

"[1] 끄기 → 확인 → 스크립트가 키를 잡음 → 켜기 → 확인 → 등록 실패 문구 → Win+Alt+S 가 앱을 부르지 않음"
if (MakeFailed) {
    WatchNotice
    Mark (-not [Drv]::KeyFree()) '등록 실패 뒤에도 Win+Alt+S 는 스크립트가 잡고 있다'
    PressFromOther '[1] 키를 잡은 동안' $false
    [Drv]::Release()
    Write-Host '    Win+Alt+S 를 놓음 (hotkey_fail_check 의 [5])'

    "[2] 아무것도 바꾸지 않고 설정 → 확인 → Win+Alt+S 로 창이 뜬다"
    if (Settings '그대로' $null) {
        Mark (-not [Drv]::KeyFree()) ("설정 확인 뒤 앱이 Win+Alt+S 를 다시 등록 {0}" -f $(if (-not [Drv]::KeyFree()) { '함' } else { '안 함' }))
        PressFromOther '[2]' $true
    }
}

"[3] 같은 상황(등록 실패 → 키 놓음)에서 끄기 → 확인, 켜기 → 확인 → 창이 뜬다"
if (-not $script:stop -and (MakeFailed)) {
    [Drv]::Wait(9000)
    [Drv]::Release()
    Write-Host '    Win+Alt+S 를 놓음'
    if ((Settings '끄기' ${function:SetOff}) -and (Settings '켜기' ${function:SetOn})) {
        Mark (-not [Drv]::KeyFree()) ("끄기 · 켜기 뒤 앱이 Win+Alt+S 를 다시 등록 {0}" -f $(if (-not [Drv]::KeyFree()) { '함' } else { '안 함' }))
        PressFromOther '[3]' $true
    }
}

"[4] Win+Alt+S 를 여러 번 → 한 번씩만 반응"
if (-not $script:stop) {
    for ($i = 1; $i -le 5; $i++) { PressFromOther "[4] 다른 앱에서 $i 번째" $true }
    [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
    [Drv]::FgHits = 0
    for ($i = 1; $i -le 3; $i++) { [Drv]::WinAltS(); [Drv]::Wait(700) }
    [Drv]::Wait(800)
    $isApp = [Drv]::GetForegroundWindow() -eq $hwnd
    Mark ($isApp -and [Drv]::FgHits -le 3) ("[4] 앱이 맨 앞일 때 3번 → 앱이 그대로 맨 앞 {0} / 앞으로 온 횟수 {1} (기대: 예 / 3 이하, 숨었다 다시 뜨지 않음)" -f $(if ($isApp) { '예' } else { '아니오' }), [Drv]::FgHits)
}

"[정리] 처음 상태로 되돌림 · 확인용 창 닫기"
[Drv]::Release()
$script:stop = $false
if ($orig -eq 0) { [void](Settings '처음처럼 끄기' ${function:SetOff}) }
elseif ($orig -eq 1 -and [Drv]::KeyFree()) { [void](Settings '처음처럼 켜기 (다시 등록)' ${function:SetOn}) }
[Drv]::UnhookFg()
[Drv]::CloseOther()
[void][Drv]::Fg($hwnd)

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 등록 실패 뒤 설정 확인만으로, 또는 끄기 · 켜기로 다시 등록되고, Win+Alt+S 는 누를 때마다 한 번씩만 반응한다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
