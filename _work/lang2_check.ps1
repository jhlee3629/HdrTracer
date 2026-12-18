param([string]$Only)
$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

$eap0 = $ErrorActionPreference; $ErrorActionPreference = 'Stop'
try {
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

    public static void CtrlClickAt(int x, int y)
    {
        SetCursorPos(x, y);
        Wait(40);
        Key(0x11, true);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Key(0x11, false);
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

    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);
    static IntPtr pingTarget;
    static Thread pinger;
    static volatile bool pinging;
    static readonly object pg = new object();
    static long pingMax, pingHung;
    public static void StartPing(IntPtr h)
    {
        pingTarget = h; pinging = true;
        pinger = new Thread(() =>
        {
            var c = Stopwatch.StartNew();
            while (pinging)
            {
                long t0 = c.ElapsedMilliseconds;
                IntPtr r;
                SendMessageTimeout(pingTarget, 0, IntPtr.Zero, IntPtr.Zero, 0, 30000, out r);
                long ms = c.ElapsedMilliseconds - t0;
                bool hung = IsHungAppWindow(pingTarget);
                lock (pg) { if (ms > pingMax) pingMax = ms; if (hung) pingHung++; }
                Thread.Sleep(30);
            }
        });
        pinger.IsBackground = true; pinger.Start();
    }
    public static void ResetPing() { lock (pg) { pingMax = 0; pingHung = 0; } }
    public static long PingMax { get { lock (pg) return pingMax; } }
    public static long PingHung { get { lock (pg) return pingHung; } }
    public static void StopPing() { pinging = false; if (pinger != null) pinger.Join(31000); }

    static IntPtr mainH;
    public static void SetMain(IntPtr h) { mainH = h; }

    public static AutomationElement El(string id)
    {
        try { return Find(AutomationElement.FromHandle(mainH), id); } catch { return null; }
    }

    public static bool Shown(string id)
    {
        var e = El(id);
        if (e == null) return false;
        try { return !e.Current.IsOffscreen && !e.Current.BoundingRectangle.IsEmpty; } catch { return false; }
    }

    public static System.Windows.Rect RectOf(string id)
    {
        var e = El(id);
        if (e == null) return System.Windows.Rect.Empty;
        try { return e.Current.BoundingRectangle; } catch { return System.Windows.Rect.Empty; }
    }

    public static string HelpOf(string id)
    {
        var e = El(id);
        if (e == null) return null;
        try { return e.Current.HelpText; } catch { return null; }
    }

    public static string FocusId()
    {
        try
        {
            var f = AutomationElement.FocusedElement;
            if (f == null) return "";
            var id = f.Current.AutomationId;
            if (!string.IsNullOrEmpty(id)) return id;
            return "(" + f.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + " " + f.Current.Name + ")";
        }
        catch { return ""; }
    }

    public static void ClickId(string id)
    {
        var r = RectOf(id);
        if (r.IsEmpty) return;
        LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
    }

    public static void ShiftTab()
    {
        Key(0x10, true); Key(0x09, true); Key(0x09, false); Key(0x10, false);
    }

    public static void ParkFar()
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.5), (int)(ListTop + ListHeight * 0.6));
        Wait(30);
    }

    public static double[] Dash(string id)
    {
        var r = RectOf(id);
        if (r.IsEmpty) return new double[] { -1, 0, 0, 0 };
        int L = (int)r.Left, T = (int)r.Top, W = (int)r.Width, H = (int)r.Height;
        if (W <= 4 || H <= 4) return new double[] { -1, 0, 0, 0 };
        using (var bmp = new Bitmap(W, H))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(L, T, 0, 0, new Size(W, H));
            double best = 0; double sr = 0, sg = 0, sb = 0; int sn = 0;
            int inset = (int)Math.Round(2 * Scale);
            for (int d = -1; d <= 1; d++)
            {
                int y1 = inset + d, y2 = H - 1 - inset - d, x1 = inset + d, x2 = W - 1 - inset - d;
                int hit = 0, all = 0; double rr = 0, gg = 0, bb = 0;
                Action<int, int> probe = (x, y) =>
                {
                    if (x < 0 || y < 0 || x >= W || y >= H) return;
                    all++;
                    var c = bmp.GetPixel(x, y);
                    int mx = Math.Max(c.R, Math.Max(c.G, c.B)), mn = Math.Min(c.R, Math.Min(c.G, c.B));
                    if (mn >= 150 && mx - mn <= 30) { hit++; rr += c.R; gg += c.G; bb += c.B; }
                };
                for (int x = x1 + 2; x <= x2 - 2; x++) { probe(x, y1); probe(x, y2); }
                for (int y = y1 + 2; y <= y2 - 2; y++) { probe(x1, y); probe(x2, y); }
                double f = all > 0 ? (double)hit / all : 0;
                if (f > best) { best = f; if (hit > 0) { sr = rr / hit; sg = gg / hit; sb = bb / hit; sn = hit; } }
            }
            return new double[] { best, sr, sg, sb };
        }
    }

    public static AutomationElement HistoryFirst(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var e = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (e == null) continue;
                var it = e.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
                if (it != null) return it;
            }
            catch { }
        }
        return null;
    }

    public static int InkRows()
    {
        int w = (int)ListWidth, h = (int)ListHeight;
        if (w <= 0 || h <= 0) return -1;
        int n = 0;
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen((int)ListLeft, (int)ListTop, 0, 0, new Size(w, h));
            for (int k = 0; k < SlotCount; k++)
            {
                int y0 = (int)(RowH * k), y1 = (int)(RowH * (k + 1));
                bool ink = false;
                for (int y = y0; y < y1 && y < h && !ink; y++)
                    for (int x = (int)(6 * Scale); x < (int)(30 * Scale) && x < w; x++)
                    {
                        var c = bmp.GetPixel(x, y);
                        if (c.B >= 200 && c.R <= 170 && c.G >= 130 && c.G <= 225 && c.B - c.R >= 60) { ink = true; break; }
                    }
                if (ink) n++;
            }
        }
        return n;
    }

    public static bool SetText(string v)
    {
        try { ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v); return true; } catch { return false; }
    }

    public static int ListItems()
    {
        try { return ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)).Count; } catch { return -1; }
    }

    public static void AltTab()
    {
        keybd_event(0x12, 0, 0, UIntPtr.Zero);
        Wait(40);
        keybd_event(0x09, 0, 0, UIntPtr.Zero);
        keybd_event(0x09, 0, 2, UIntPtr.Zero);
        Wait(40);
        keybd_event(0x12, 0, 2, UIntPtr.Zero);
    }

    public static bool IsOther(IntPtr h) { return other != null && h == other.Handle; }

    public static void ClickOther()
    {
        if (other == null) return;
        var r = other.RectangleToScreen(other.ClientRectangle);
        LeftAt(r.Left + r.Width / 2, r.Top + r.Height / 2);
    }

    public static double HeaderDash(string id)
    {
        var r = RectOf(id);
        if (r.IsEmpty) return -1;
        int L = (int)r.Left, T = (int)r.Top, W = (int)r.Width, H = (int)r.Height;
        if (W <= 6 || H <= 6) return -1;
        using (var bmp = new Bitmap(W, H))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(L, T, 0, 0, new Size(W, H));
            Func<int, int, bool> lit = (x, y) =>
            {
                if (x < 0 || y < 0 || x >= W || y >= H) return false;
                var c = bmp.GetPixel(x, y);
                int mx = Math.Max(c.R, Math.Max(c.G, c.B)), mn = Math.Min(c.R, Math.Min(c.G, c.B));
                return mn >= 150 && mx - mn <= 30;
            };
            int xa = (int)Math.Round(8 * Scale), xb = W - 1 - (int)Math.Round(8 * Scale);
            double best = 0;
            for (int y = (int)(2 * Scale); y <= (int)Math.Ceiling(5 * Scale); y++)
            {
                int hit = 0, all = 0;
                for (int x = xa; x <= xb; x++) { all++; if (lit(x, y)) hit++; }
                double ft = all > 0 ? (double)hit / all : 0;
                int yb = H - 1 - (y - 0);
                hit = 0; all = 0;
                for (int x = xa; x <= xb; x++) { all++; if (lit(x, yb)) hit++; }
                double fb = all > 0 ? (double)hit / all : 0;
                double f = Math.Min(ft, fb);
                if (f > best) best = f;
            }
            return best;
        }
    }

    [DllImport("user32.dll")] public static extern bool IsZoomed(IntPtr h);

    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode)] public static extern int StrCmpLogicalW(string a, string b);

    public static int UpperNatural(string a, string b)
    {
        int i = 0, j = 0;
        while (i < a.Length && j < b.Length)
        {
            if (char.IsDigit(a[i]) && char.IsDigit(b[j]))
            {
                int si = i, sj = j;
                while (i < a.Length && char.IsDigit(a[i])) i++;
                while (j < b.Length && char.IsDigit(b[j])) j++;
                string x = a.Substring(si, i - si).TrimStart('0'), y = b.Substring(sj, j - sj).TrimStart('0');
                if (x.Length != y.Length) return x.Length.CompareTo(y.Length);
                int c = string.CompareOrdinal(x, y);
                if (c != 0) return c;
                continue;
            }
            char ca = char.ToUpperInvariant(a[i]), cb = char.ToUpperInvariant(b[j]);
            if (ca != cb) return ca.CompareTo(cb);
            i++; j++;
        }
        return (a.Length - i).CompareTo(b.Length - j);
    }

    public static double ViewSize()
    {
        try { return ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).Current.VerticalViewSize; } catch { return -1; }
    }

    public static void ShiftClickSlot(int k)
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + RowH * (k + 0.5)));
        Wait(30);
        Key(0x10, true);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Key(0x10, false);
        Wait(30);
        Park();
    }
    static AutomationElement FindButton(AutomationElement root, string name)
    {
        try { return root.FindFirst(TreeScope.Descendants, new AndCondition(new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button), new PropertyCondition(AutomationElement.NameProperty, name))); } catch { return null; }
    }

    public static IntPtr FindConfirm(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            if (Cls(h) == "#32770") continue;
            try
            {
                var e = AutomationElement.FromHandle(h);
                if (FindButton(e, "취소") != null && FindButton(e, "확인") != null) return h;
            }
            catch { }
        }
        return IntPtr.Zero;
    }

    public static IntPtr WaitConfirm(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms)
        {
            var h = FindConfirm(pid, main);
            if (h != IntPtr.Zero) return h;
            Wait(50);
        }
        return IntPtr.Zero;
    }

    public static string DlgText(IntPtr h)
    {
        var parts = new List<string>();
        try
        {
            var all = AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text));
            foreach (AutomationElement t in all) { var n = t.Current.Name; if (!string.IsNullOrEmpty(n)) parts.Add(n); }
        }
        catch { }
        return string.Join(" | ", parts);
    }

    public static bool CancelConfirm(IntPtr h, int pid, IntPtr main)
    {
        try
        {
            var b = FindButton(AutomationElement.FromHandle(h), "취소");
            if (b != null) ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
        }
        catch { }
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 2000) { if (FindConfirm(pid, main) == IntPtr.Zero) return true; Wait(50); }
        PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero);
        Wait(800);
        return FindConfirm(pid, main) == IntPtr.Zero;
    }

    public static bool ScrollTo(double p)
    {
        try { ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).SetScrollPercent(ScrollPattern.NoScroll, p); return true; } catch { return false; }
    }

    public static void HoverSlot(int k)
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + RowH * (k + 0.5)));
        Wait(400);
    }

    public static void Drag(int k, int x1, int y1)
    {
        int x0 = (int)(ListLeft + ListWidth * 0.35), y0 = (int)(ListTop + RowH * (k + 0.5));
        SetCursorPos(x0, y0); Wait(60);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); Wait(80);
        for (int s = 1; s <= 6; s++) { SetCursorPos(x0 + s * 3, y0 + s * 2); Wait(30); }
        for (int s = 1; s <= 30; s++) { SetCursorPos(x0 + (x1 - x0) * s / 30, y0 + (y1 - y0) * s / 30); Wait(25); }
        Wait(400);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Wait(300);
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

    public static bool Vis(IntPtr h) { return IsWindowVisible(h); }
    public static void SysClose(IntPtr h) { PostMessage(h, 0x0112, new IntPtr(0xF060), IntPtr.Zero); }
    public static bool SearchEnabled() { try { return SearchEl != null && SearchEl.Current.IsEnabled; } catch { return false; } }
    public static bool Answers(IntPtr h, uint ms) { IntPtr r; return SendMessageTimeout(h, 0, IntPtr.Zero, IntPtr.Zero, 2, ms, out r) != IntPtr.Zero; }

    public static string ExitByMenu(int pid, IntPtr main)
    {
        var b = El("MenuDropdownButton");
        if (b == null) return null;
        try { ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { ClickId("MenuDropdownButton"); }
        var m = WaitMenu(pid, main, 2500);
        if (m == null) return null;
        var items = m.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem));
        if (items.Count == 0) return null;
        var last = items[items.Count - 1];
        string name = "";
        try { name = last.Current.Name; } catch { }
        try { ((InvokePattern)last.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); }
        catch
        {
            try { var r = last.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); } catch { return null; }
        }
        return name;
    }

    public static string[] VisRows()
    {
        var res = new List<string>();
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            var all = ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
            foreach (AutomationElement it in all)
            {
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty || r.Bottom <= lr.Top + 2 || r.Top >= lr.Bottom - 2) continue;
                object pt;
                bool sel = it.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pt) && ((SelectionItemPattern)pt).Current.IsSelected;
                var parts = new List<string>();
                foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)))
                {
                    string n = null;
                    try { n = t.Current.Name; } catch { }
                    if (!string.IsNullOrEmpty(n)) parts.Add(n);
                }
                res.Add((sel ? "S|" : "U|") + string.Join(" · ", parts));
            }
        }
        catch { }
        return res.ToArray();
    }

    public static int[] SelVisible()
    {
        int sel = 0, vis = 0;
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            var all = ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
            foreach (AutomationElement it in all)
            {
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty || r.Bottom <= lr.Top + 2 || r.Top >= lr.Bottom - 2) continue;
                vis++;
                object pt;
                if (it.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pt) && ((SelectionItemPattern)pt).Current.IsSelected) sel++;
            }
        }
        catch { }
        return new int[] { sel, vis };
    }

    public static string[] NamesLike(string key)
    {
        var res = new List<string>();
        try
        {
            var texts = ListEl.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text));
            foreach (AutomationElement t in texts)
            {
                string n = null;
                try { n = t.Current.Name; } catch { }
                if (n != null && n.IndexOf(key, StringComparison.OrdinalIgnoreCase) >= 0 && n.IndexOf('\\') < 0) res.Add(n);
            }
        }
        catch { }
        return res.ToArray();
    }

    static bool HasEdit(AutomationElement e)
    {
        try { return e.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit)) != null; } catch { return false; }
    }

    public static IntPtr FindInput(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            if (Cls(h) == "#32770") continue;
            try
            {
                var e = AutomationElement.FromHandle(h);
                if (FindButton(e, "확인") != null && HasEdit(e)) return h;
            }
            catch { }
        }
        return IntPtr.Zero;
    }

    public static IntPtr FindAsk(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main))
        {
            if (Cls(h) == "#32770") continue;
            try
            {
                var e = AutomationElement.FromHandle(h);
                if (FindButton(e, "확인") != null && FindButton(e, "취소") != null && !HasEdit(e)) return h;
            }
            catch { }
        }
        return IntPtr.Zero;
    }

    public static IntPtr WaitInput(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms) { var h = FindInput(pid, main); if (h != IntPtr.Zero) return h; Wait(40); }
        return IntPtr.Zero;
    }

    public static IntPtr WaitAsk(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < ms) { var h = FindAsk(pid, main); if (h != IntPtr.Zero) return h; Wait(40); }
        return IntPtr.Zero;
    }

    public static string InputValue(IntPtr h)
    {
        try
        {
            var ed = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
            return ((ValuePattern)ed.GetCurrentPattern(ValuePattern.Pattern)).Current.Value;
        }
        catch { return null; }
    }

    public static bool SetInput(IntPtr h, string v)
    {
        try
        {
            var ed = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Edit));
            ((ValuePattern)ed.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v);
            Wait(150);
            return InputValue(h) == v;
        }
        catch { return false; }
    }

    static List<string> Texts(AutomationElement it)
    {
        var res = new List<string>();
        foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)))
        {
            string n = null;
            try { n = t.Current.Name; } catch { }
            if (!string.IsNullOrEmpty(n)) res.Add(n);
        }
        return res;
    }

    public static AutomationElement ItemOf(string a, string b)
    {
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty || r.Top < lr.Top - 2 || r.Bottom > lr.Bottom + 2) continue;
                foreach (var n in Texts(it)) if (n == a || (b != null && n == b)) return it;
            }
        }
        catch { }
        return null;
    }

    public static double[] ItemRect(string name)
    {
        var it = ItemOf(name, null);
        if (it == null) return null;
        try { var r = it.Current.BoundingRectangle; return new double[] { r.Left, r.Top, r.Right, r.Bottom }; } catch { return null; }
    }

    public static string ItemTexts(string name)
    {
        var it = ItemOf(name, null);
        if (it == null) return null;
        try { return string.Join(" · ", Texts(it)); } catch { return null; }
    }

    static string State(AutomationElement it, string oldName, string newName)
    {
        List<string> t;
        try { t = Texts(it); } catch { return null; }
        if (t.Contains(newName)) return "N";
        if (t.Contains(oldName)) return "O";
        return "X:" + string.Join(" · ", t);
    }

    public static string Watch(string oldName, string newName, int ms, IntPtr dlg, string newPath)
    {
        var it = ItemOf(oldName, null);
        if (it == null) return null;
        ResetPing();
        var sw = Stopwatch.StartNew();
        Press(0x0D, false);
        long first = -1, lastOld = -1, gone = -1, disk = -1, pingFirst = -1;
        int samples = 0, oldAfter = 0, other = 0, refind = 0;
        string otherEx = "";
        while (sw.ElapsedMilliseconds < ms)
        {
            string st = State(it, oldName, newName);
            if (st == null || st.StartsWith("X:"))
            {
                var it2 = ItemOf(oldName, newName);
                refind++;
                if (it2 != null) { it = it2; st = State(it, oldName, newName); }
            }
            long now = sw.ElapsedMilliseconds;
            if (gone < 0 && !IsWindowVisible(dlg)) gone = now;
            if (disk < 0 && (System.IO.File.Exists(newPath) || System.IO.Directory.Exists(newPath))) disk = now;
            samples++;
            if (st == "N") { if (first < 0) { first = now; pingFirst = PingMax; } }
            else if (st == "O") { if (first >= 0) { oldAfter++; lastOld = now; } }
            else { other++; if (otherEx == "" && st != null) otherEx = st; }
            Thread.Sleep(2);
        }
        return first + "|" + samples + "|" + oldAfter + "|" + lastOld + "|" + other + "|" + refind + "|" + gone + "|" + disk + "|" + pingFirst + "|" + PingMax + "|" + otherEx;
    }

    public static int IsSel(string name)
    {
        var it = ItemOf(name, null);
        if (it == null) return -1;
        try { object pt; return it.TryGetCurrentPattern(SelectionItemPattern.Pattern, out pt) && ((SelectionItemPattern)pt).Current.IsSelected ? 1 : 0; } catch { return -1; }
    }

    static Bitmap iconSnap;

    static Bitmap Strip(string name)
    {
        var it = ItemOf(name, null);
        if (it == null) return null;
        System.Windows.Rect ir, tr = System.Windows.Rect.Empty;
        try
        {
            ir = it.Current.BoundingRectangle;
            foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)))
                if (t.Current.Name == name) { tr = t.Current.BoundingRectangle; break; }
        }
        catch { return null; }
        if (tr.IsEmpty) return null;
        int m = (int)Math.Ceiling(3 * Scale), w = (int)(24 * Scale), x = (int)tr.Left - w, y = (int)ir.Top + m, h = (int)ir.Height - 2 * m;
        if (w <= 0 || h <= 0) return null;
        var bmp = new Bitmap(w, h);
        using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
        return bmp;
    }

    static int Dist(Color a, Color b) { return Math.Abs(a.R - b.R) + Math.Abs(a.G - b.G) + Math.Abs(a.B - b.B); }

    public static bool SnapIcon(string name)
    {
        if (iconSnap != null) { iconSnap.Dispose(); iconSnap = null; }
        iconSnap = Strip(name);
        return iconSnap != null;
    }

    public static int IconDiff(string name)
    {
        if (iconSnap == null) return -1;
        using (var now = Strip(name))
        {
            if (now == null || now.Width != iconSnap.Width || now.Height != iconSnap.Height) return -1;
            int sx = 1, sy = 1;
            Color ba = iconSnap.GetPixel(sx, sy), bb = now.GetPixel(sx, sy);
            int diff = 0;
            for (int y = 0; y < now.Height; y++)
                for (int x = 0; x < now.Width; x++)
                {
                    Color ca = iconSnap.GetPixel(x, y), cb = now.GetPixel(x, y);
                    bool ia = Dist(ca, ba) > 40, ib = Dist(cb, bb) > 40;
                    if (ia != ib || (ia && Dist(ca, cb) > 60)) diff++;
                }
            return diff;
        }
    }

    [DllImport("shell32.dll")] static extern void SHChangeNotify(int e, uint f, IntPtr a, IntPtr b);
    public static void AssocChanged() { SHChangeNotify(0x08000000, 0, IntPtr.Zero, IntPtr.Zero); }

    public static int SelUia()
    {
        try { return ((SelectionPattern)ListEl.GetCurrentPattern(SelectionPattern.Pattern)).Current.GetSelection().Length; } catch { return -1; }
    }

    static string TextsOf(AutomationElement it)
    {
        var parts = new List<string>();
        try
        {
            foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)))
            {
                string n = null;
                try { n = t.Current.Name; } catch { }
                if (!string.IsNullOrEmpty(n)) parts.Add(n);
            }
        }
        catch { }
        return string.Join(" | ", parts);
    }

    public static string SelTexts()
    {
        var res = new List<string>();
        try
        {
            foreach (var it in ((SelectionPattern)ListEl.GetCurrentPattern(SelectionPattern.Pattern)).Current.GetSelection()) res.Add(TextsOf(it));
        }
        catch { }
        return string.Join("\n", res);
    }

    public static string TextAt(int k)
    {
        try
        {
            double cy = ListTop + RowH * (k + 0.5);
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                System.Windows.Rect r;
                try { r = it.Current.BoundingRectangle; } catch { continue; }
                if (!r.IsEmpty && r.Top <= cy && r.Bottom >= cy) return TextsOf(it);
            }
        }
        catch { }
        return "";
    }

    public static bool FocusSearch()
    {
        try { SearchEl.SetFocus(); Wait(200); return true; } catch { return false; }
    }

    public static void Hold(byte vk, int count, int gap)
    {
        for (int i = 0; i < count; i++) { Key(vk, true); Wait(gap); }
        Key(vk, false);
        Wait(gap);
    }

    public static void DoubleSlot(int k)
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + RowH * (k + 0.5)));
        Wait(40);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(60);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Wait(40);
        Park();
    }

    public static List<IntPtr> Explorers()
    {
        var res = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            if (IsWindowVisible(h) && Cls(h) == "CabinetWClass") res.Add(h);
            return true;
        }, IntPtr.Zero);
        return res;
    }

    public static string Title(IntPtr h)
    {
        var sb = new System.Text.StringBuilder(512);
        GetWindowText(h, sb, 512);
        return sb.ToString();
    }

    public static string ExplorerSel(IntPtr h)
    {
        try
        {
            var v = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ClassNameProperty, "UIItemsView"));
            if (v == null) return null;
            var res = new List<string>();
            foreach (var it in ((SelectionPattern)v.GetCurrentPattern(SelectionPattern.Pattern)).Current.GetSelection())
            {
                try { res.Add(it.Current.Name); } catch { }
            }
            return string.Join("|", res);
        }
        catch { return null; }
    }

    public static List<IntPtr> WinsOfPid(int pid)
    {
        var res = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            uint wp;
            WinPid(h, out wp);
            if (wp == pid && IsWindowVisible(h)) res.Add(h);
            return true;
        }, IntPtr.Zero);
        return res;
    }

    public static string Info(IntPtr h)
    {
        string t = DlgText(h).Replace("\r", " ").Replace("\n", " ");
        return Cls(h) + " '" + Title(h) + "'" + (t.Length > 0 ? " [" + t + "]" : "");
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowEx(IntPtr parent, IntPtr after, string cls, string title);

    public static int PidOf(IntPtr h) { uint wp; WinPid(h, out wp); return (int)wp; }

    public static IntPtr OpenWithWin(int pid)
    {
        IntPtr fg = GetForegroundWindow();
        if (fg != IntPtr.Zero && PidOf(fg) == pid && IsWindowVisible(fg) && Cls(fg) == "Open With") return fg;
        IntPtr h = IntPtr.Zero;
        while ((h = FindWindowEx(IntPtr.Zero, h, "Open With", null)) != IntPtr.Zero)
            if (PidOf(h) == pid && IsWindowVisible(h)) return h;
        return IntPtr.Zero;
    }

    public static string FocusOf(int pid)
    {
        try
        {
            var f = AutomationElement.FocusedElement;
            if (f == null || f.Current.ProcessId != pid) return "";
            return f.Current.Name;
        }
        catch { return ""; }
    }

    public static string NameWith(int pid, string part)
    {
        try
        {
            var w = TreeWalker.RawViewWalker;
            var e = AutomationElement.FocusedElement;
            if (e == null || e.Current.ProcessId != pid) return "";
            AutomationElement top = e;
            while (e != null && e != AutomationElement.RootElement)
            {
                string n = null;
                try { n = e.Current.Name; } catch { }
                if (!string.IsNullOrEmpty(n) && n.Contains(part)) return n;
                int ep = -1;
                try { ep = e.Current.ProcessId; } catch { }
                if (ep != pid) break;
                top = e;
                e = w.GetParent(e);
            }
            foreach (AutomationElement x in top.FindAll(TreeScope.Subtree, Condition.TrueCondition))
            {
                string n = null;
                try { n = x.Current.Name; } catch { }
                if (!string.IsNullOrEmpty(n) && n.Contains(part)) return n;
            }
        }
        catch { }
        return "";
    }

    public static void CloseWin(IntPtr h) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); }

    [DllImport("kernel32.dll")] static extern IntPtr OpenProcess(uint a, bool inh, int pid);
    [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll")] static extern bool OpenProcessToken(IntPtr p, uint a, out IntPtr t);
    [DllImport("advapi32.dll")] static extern bool GetTokenInformation(IntPtr t, int c, out int v, int len, out int ret);

    public static int Elevated(int pid)
    {
        IntPtr ph = OpenProcess(0x1000, false, pid);
        if (ph == IntPtr.Zero) return -1;
        try
        {
            IntPtr th;
            if (!OpenProcessToken(ph, 0x0008, out th)) return -1;
            try
            {
                int v, r;
                if (!GetTokenInformation(th, 20, out v, 4, out r)) return -1;
                return v != 0 ? 1 : 0;
            }
            finally { CloseHandle(th); }
        }
        finally { CloseHandle(ph); }
    }

    public static bool OkConfirm(IntPtr h)
    {
        try
        {
            var b = FindButton(AutomationElement.FromHandle(h), "확인");
            if (b == null) return false;
            ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
            return true;
        }
        catch { return false; }
    }

    public static string VisNames()
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                System.Windows.Rect r;
                try { r = it.Current.BoundingRectangle; } catch { continue; }
                if (r.IsEmpty) continue;
                res.Add(TextsOf(it));
            }
        }
        catch { }
        return string.Join("\n", res);
    }

    public static int Ink()
    {
        int w = (int)ListWidth, h = (int)ListHeight, n = 0;
        using (var bmp = new Bitmap(w, h, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(bmp))
                g.CopyFromScreen((int)ListLeft, (int)ListTop, 0, 0, new Size(w, h));
            var d = bmp.LockBits(new Rectangle(0, 0, w, h), System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            try
            {
                int stride = d.Stride;
                byte[] px = new byte[stride * h];
                Marshal.Copy(d.Scan0, px, 0, px.Length);
                for (int k = 0; k < SlotCount; k++)
                {
                    int cy = (int)(RowH * (k + 0.5));
                    int bx = (int)(3 * Scale);
                    int hit = 0;
                    for (int dy = -2; dy <= 2; dy += 2)
                    {
                        int y = cy + (int)(dy * Scale);
                        if (y < 0 || y >= h) continue;
                        int o0 = y * stride + bx * 4;
                        int lb = (px[o0] + px[o0 + 1] + px[o0 + 2]) / 3;
                        for (int x = (int)(w * 0.08); x < (int)(w * 0.6); x += 2)
                        {
                            int o = y * stride + x * 4;
                            int l = (px[o] + px[o + 1] + px[o + 2]) / 3;
                            if (Math.Abs(l - lb) > 60) hit++;
                        }
                    }
                    if (hit >= 3) n++;
                }
            }
            finally { bmp.UnlockBits(d); }
        }
        return n;
    }

    public static string ClsOf(IntPtr h) { return Cls(h); }

    public static string ClickPrefix(IntPtr h, string prefix)
    {
        try
        {
            foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                string n = null;
                try { n = b.Current.Name; } catch { }
                if (n == null || !n.StartsWith(prefix)) continue;
                ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke();
                return n;
            }
        }
        catch { }
        return "";
    }

    public static string Buttons(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                try { res.Add(b.Current.Name); } catch { }
            }
        }
        catch { }
        return string.Join(",", res);
    }

    [StructLayout(LayoutKind.Sequential)] struct CI { public int cbSize; public int flags; public IntPtr hCursor; public int x; public int y; }
    [DllImport("user32.dll")] static extern bool GetCursorInfo(ref CI ci);
    [DllImport("user32.dll")] static extern IntPtr LoadCursor(IntPtr inst, int id);
    [StructLayout(LayoutKind.Sequential)] struct WR2 { public int L, T, R, B; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out WR2 r);
    [DllImport("user32.dll")] static extern bool MoveWindow(IntPtr h, int x, int y, int w, int ht, bool paint);

    public static int[] WinRect(IntPtr h) { WR2 r; GetWindowRect(h, out r); return new int[] { r.L, r.T, r.R - r.L, r.B - r.T }; }
    public static void MoveWin(IntPtr h, int x, int y, int w, int ht) { MoveWindow(h, x, y, w, ht, true); }
    public static long CursorNow() { var c = new CI(); c.cbSize = Marshal.SizeOf(typeof(CI)); GetCursorInfo(ref c); return (long)c.hCursor; }
    public static long CursorStd(int id) { return (long)LoadCursor(IntPtr.Zero, id); }
    public static bool Hung(IntPtr h) { return IsHungAppWindow(h); }
    public static void KeyD(byte vk) { Key(vk, true); }
    public static void KeyU(byte vk) { Key(vk, false); }
    public static void Down(int x, int y) { SetCursorPos(x, y); mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(40); mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero); }
    public static void MoveTo(int x, int y) { SetCursorPos(x, y); mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero); }
    public static void Up() { mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero); }

    public static double ScrollPct()
    {
        try { return ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).Current.VerticalScrollPercent; } catch { return -1; }
    }

    public static int[] ThumbRect()
    {
        try
        {
            foreach (AutomationElement t in ListEl.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Thumb)))
            {
                var r = t.Current.BoundingRectangle;
                if (r.IsEmpty || r.Height < r.Width) continue;
                return new int[] { (int)r.Left, (int)r.Top, (int)r.Width, (int)r.Height };
            }
        }
        catch { }
        return null;
    }

    public static int[] EmptyPoint(IntPtr h)
    {
        try
        {
            var v = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ClassNameProperty, "UIItemsView"));
            if (v == null) return null;
            var vr = v.Current.BoundingRectangle;
            var items = new List<System.Windows.Rect>();
            foreach (AutomationElement it in v.FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    var ct = it.Current.ControlType;
                    if (ct != ControlType.ListItem && ct != ControlType.Header && ct != ControlType.HeaderItem && ct != ControlType.Group && ct != ControlType.ScrollBar) continue;
                    var r = it.Current.BoundingRectangle;
                    if (!r.IsEmpty) { r.Inflate(6, 6); items.Add(r); }
                }
                catch { }
            }
            for (double y = vr.Bottom - 40; y > vr.Top + 60; y -= 15)
                for (double x = vr.Left + vr.Width * 0.5; x < vr.Right - 40; x += 20)
                {
                    bool hit = false;
                    foreach (var r in items) if (r.Contains(new System.Windows.Point(x, y))) { hit = true; break; }
                    if (!hit) return new int[] { (int)x, (int)y };
                }
        }
        catch { }
        return null;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode, EntryPoint = "FindWindowExW")] static extern IntPtr FindWin2(IntPtr parent, IntPtr after, string cls, string title);

    public static List<IntPtr> OpWindows()
    {
        var pids = new HashSet<int>();
        foreach (var pr in Process.GetProcessesByName("explorer")) pids.Add(pr.Id);
        var res = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            if (!IsWindowVisible(h)) return true;
            uint wp; WinPid(h, out wp);
            string c = Cls(h), t = Title(h);
            if ((pids.Contains((int)wp) && (c == "OperationStatusWindow" || c == "#32770")) || t.StartsWith("중단된 작업")) res.Add(h);
            return true;
        }, IntPtr.Zero);
        IntPtr x = IntPtr.Zero;
        while ((x = FindWin2(IntPtr.Zero, x, "OperationStatusWindow", null)) != IntPtr.Zero)
            if (IsWindowVisible(x) && !res.Contains(x)) res.Add(x);
        IntPtr fg = GetForegroundWindow();
        if (fg != IntPtr.Zero && !res.Contains(fg) && (Title(fg).StartsWith("중단된 작업") || Cls(fg) == "OperationStatusWindow")) res.Add(fg);
        return res;
    }

    public static string FgInfo()
    {
        IntPtr fg = GetForegroundWindow();
        uint wp; WinPid(fg, out wp);
        string pn = "?";
        try { pn = Process.GetProcessById((int)wp).ProcessName; } catch { }
        return pn + " · " + Cls(fg) + " · '" + Title(fg) + "'";
    }

    public static string CheckAll(IntPtr h)
    {
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.CheckBox)))
            {
                string n = null;
                try { n = e.Current.Name; } catch { }
                if (n == null || !n.StartsWith("모든 항목에 같은 작업")) continue;
                var tp = (TogglePattern)e.GetCurrentPattern(TogglePattern.Pattern);
                if (tp.Current.ToggleState != ToggleState.On) tp.Toggle();
                return n;
            }
        }
        catch { }
        return "";
    }

    public static string AllNames(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                string n = null;
                try { n = e.Current.Name; } catch { }
                if (!string.IsNullOrEmpty(n) && !res.Contains(n)) res.Add(n);
            }
        }
        catch { }
        return string.Join(" | ", res);
    }

    public static string Skip(IntPtr h)
    {
        try
        {
            var all = AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition);
            string[] keys = { "이 파일 건너뛰기", "파일 건너뛰기", "건너뛰기" };
            foreach (var key in keys)
                foreach (AutomationElement e in all)
                {
                    string n = null;
                    try { n = e.Current.Name; } catch { }
                    if (n == null || !n.Contains(key) || n.Contains("결정")) continue;
                    object p;
                    if (e.TryGetCurrentPattern(InvokePattern.Pattern, out p)) { ((InvokePattern)p).Invoke(); return n; }
                    if (e.TryGetCurrentPattern(SelectionItemPattern.Pattern, out p)) { ((SelectionItemPattern)p).Select(); return n; }
                    var r = e.Current.BoundingRectangle;
                    if (!r.IsEmpty) { LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); return n + " (클릭)"; }
                }
        }
        catch { }
        return "";
    }

    public static void HoldClick(int x, int y, int hold)
    {
        SetCursorPos(x, y);
        mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(20);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(hold);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    }

    public static int SlotX() { return (int)(ListLeft + ListWidth * 0.35); }
    public static int SlotY(int k) { return (int)(ListTop + RowH * (k + 0.5)); }
    public static int DblTime() { return (int)GetDoubleClickTime(); }

    static AutomationElement ByIdIn(IntPtr h, string id)
    {
        try { return AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { return null; }
    }

    public static IntPtr FindSettings(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main)) if (ByIdIn(h, "RemovableCheckBox") != null) return h;
        return IntPtr.Zero;
    }

    public static IntPtr OpenSettings(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        Fg(main);
        Wait(200);
        Ctrl(0xBC);
        while (sw.ElapsedMilliseconds < ms)
        {
            var h = FindSettings(pid, main);
            if (h != IntPtr.Zero) { Wait(400); return h; }
            Wait(100);
        }
        return IntPtr.Zero;
    }

    public static int GetCheck(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return -1; return ((TogglePattern)e.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On ? 1 : 0; } catch { return -1; }
    }

    public static bool SetCheck(IntPtr h, string id, bool on)
    {
        try
        {
            var e = ByIdIn(h, id);
            if (e == null) return false;
            var tp = (TogglePattern)e.GetCurrentPattern(TogglePattern.Pattern);
            for (int i = 0; i < 3 && (tp.Current.ToggleState == ToggleState.On) != on; i++) { tp.Toggle(); Wait(200); }
            return (tp.Current.ToggleState == ToggleState.On) == on;
        }
        catch { return false; }
    }

    public static string TextOfId(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); return e == null ? "" : e.Current.Name; } catch { return ""; }
    }

    public static bool InvokeIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return false; ((InvokePattern)e.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { return false; }
    }

    public static int[] RectIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return null; var r = e.Current.BoundingRectangle; if (r.IsEmpty) return null; return new int[] { (int)r.Left, (int)r.Top, (int)r.Right, (int)r.Bottom }; } catch { return null; }
    }

    public static string ValueIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); return e == null ? null : ((ValuePattern)e.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { return null; }
    }

    public static bool SetValueIn(IntPtr h, string id, string v)
    {
        try { var e = ByIdIn(h, id); ((ValuePattern)e.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v); return true; } catch { return false; }
    }

    public static string FocusInfo()
    {
        try { var f = AutomationElement.FocusedElement; return f.Current.ProcessId + "|" + f.Current.AutomationId + "|" + f.Current.ControlType.ProgrammaticName; } catch { return ""; }
    }

    public static string[] Layout(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    var ct = e.Current.ControlType;
                    if (ct != ControlType.Text && ct != ControlType.CheckBox && ct != ControlType.Edit && ct != ControlType.Button) continue;
                    var r = e.Current.BoundingRectangle;
                    if (r.IsEmpty) continue;
                    res.Add(e.Current.AutomationId + "|" + ct.ProgrammaticName.Replace("ControlType.", "") + "|" + (int)r.Left + "|" + (int)r.Top + "|" + (int)r.Right + "|" + (int)r.Bottom + "|" + e.Current.Name.Replace("|", "/"));
                }
                catch { }
            }
        }
        catch { }
        return res.ToArray();
    }

    public static int[] WinRectOf(IntPtr h) { try { var r = AutomationElement.FromHandle(h).Current.BoundingRectangle; return new int[] { (int)r.Left, (int)r.Top, (int)r.Right, (int)r.Bottom }; } catch { return null; } }

    public static int[] Snap(int x, int y, int w, int ht)
    {
        using (var bmp = new Bitmap(w, ht, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            var d = bmp.LockBits(new Rectangle(0, 0, w, ht), System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            var px = new int[w * ht];
            try { for (int yy = 0; yy < ht; yy++) Marshal.Copy(d.Scan0 + yy * d.Stride, px, yy * w, w); } finally { bmp.UnlockBits(d); }
            return px;
        }
    }

    static int Lum(int c) { return (((c >> 16) & 255) + ((c >> 8) & 255) + (c & 255)) / 3; }

    public static string Ring(int[] a, int[] b, int w, int ht)
    {
        var m = new bool[w * ht];
        int l = w, t = ht, r = -1, bo = -1, n = 0, gray = 0;
        for (int i = 0; i < m.Length; i++)
        {
            if (Math.Abs(Lum(a[i]) - Lum(b[i])) <= 40) continue;
            m[i] = true; n++;
            int c = b[i], R = (c >> 16) & 255, G = (c >> 8) & 255, B = c & 255;
            if (Math.Abs(R - G) < 20 && Math.Abs(G - B) < 20) gray++;
            int x = i % w, y = i / w;
            if (x < l) l = x; if (x > r) r = x; if (y < t) t = y; if (y > bo) bo = y;
        }
        if (n == 0) return "0|0|0|0|0|0|0|0|0";
        Func<int, int, bool> at = (x, y) => x >= 0 && y >= 0 && x < w && y < ht && m[y * w + x];
        Func<bool, int, double> side = (horiz, pos) =>
        {
            int hit = 0, tot = 0;
            if (horiz) { for (int x = l; x <= r; x++) { tot++; if (at(x, pos) || at(x, pos + 1) || at(x, pos - 1)) hit++; } }
            else { for (int y = t; y <= bo; y++) { tot++; if (at(pos, y) || at(pos + 1, y) || at(pos - 1, y)) hit++; } }
            return tot == 0 ? 0 : (double)hit / tot;
        };
        return string.Format("{0:F2}|{1:F2}|{2:F2}|{3:F2}|{4}|{5}|{6}|{7}|{8:F2}", side(true, t), side(true, bo), side(false, l), side(false, r), l, t, r - l + 1, bo - t + 1, (double)gray / n);
    }

    public static string LastMenu = "";
    static bool NameIs(string n, string[] cands) { foreach (var c in cands) if (n == c || (n.Length > 0 && n.Replace("_", "").IndexOf(c, StringComparison.OrdinalIgnoreCase) >= 0)) return true; return false; }
    static void Seen(List<string> seen, string n) { if (!string.IsNullOrEmpty(n) && !seen.Contains(n)) seen.Add(n); }

    static AutomationElement Clickable(AutomationElement e)
    {
        var w = TreeWalker.ControlViewWalker; var x = e;
        for (int k = 0; k < 5 && x != null; k++)
        {
            try { var ct = x.Current.ControlType; if (ct == ControlType.MenuItem || ct == ControlType.Button || ct == ControlType.RadioButton || ct == ControlType.ListItem || ct == ControlType.CheckBox) return x; } catch { }
            try { x = w.GetParent(x); } catch { x = null; }
        }
        return e;
    }

    static string ExpState(AutomationElement e)
    {
        try { return ((ExpandCollapsePattern)e.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Current.ExpandCollapseState.ToString(); } catch { return "(펼침 기능 없음)"; }
    }

    public static bool MenuPath(int pid, IntPtr main, string[] path)
    {
        LastMenu = "";
        var b = El("MenuDropdownButton");
        if (b == null) return false;
        try { ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { ClickId("MenuDropdownButton"); }
        AutomationElement cur = WaitMenu(pid, main, 2500);
        if (cur == null) return false;
        for (int i = 0; i < path.Length; i++)
        {
            AutomationElement hit = null;
            var cands = path[i].Split('|');
            var sw = Stopwatch.StartNew();
            var seen = new List<string>();
            int unnamed = 0;
            while (hit == null && sw.ElapsedMilliseconds < 2000)
            {
                var roots = new List<AutomationElement>();
                roots.Add(cur);
                foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
                unnamed = 0;
                foreach (var root in roots)
                {
                    try
                    {
                        foreach (AutomationElement it in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                        {
                            string n = ""; ControlType ct = null;
                            try { n = it.Current.Name; ct = it.Current.ControlType; } catch { continue; }
                            if (ct == ControlType.MenuItem && string.IsNullOrEmpty(n)) unnamed++;
                            if (string.IsNullOrEmpty(n)) continue;
                            Seen(seen, ct == ControlType.MenuItem ? n : ct.ProgrammaticName.Replace("ControlType.", "") + ":" + n);
                            if (NameIs(n, cands)) { hit = Clickable(it); break; }
                        }
                    }
                    catch { }
                    if (hit != null) break;
                }
                if (hit == null) Wait(100);
            }
            if (hit == null) { LastMenu = (i + 1) + "단계 '" + path[i] + "' 없음 · 보인 메뉴 항목: " + (seen.Count == 0 ? "(없음)" : string.Join(" / ", seen.ToArray())) + (unnamed > 0 ? " · 이름 없는 메뉴 항목 " + unnamed + "개" : "") + (i > 0 ? " · 앞 단계 펼침 상태 " + ExpState(cur) : ""); Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(150); Press(0x1B, false); return false; }
            if (i < path.Length - 1)
            {
                try { ((ExpandCollapsePattern)hit.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand(); } catch { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
                Wait(400);
                try { if (((ExpandCollapsePattern)hit.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Current.ExpandCollapseState != ExpandCollapseState.Expanded) { var r2 = hit.Current.BoundingRectangle; LeftAt((int)(r2.Left + r2.Width / 2), (int)(r2.Top + r2.Height / 2)); Wait(400); } } catch { }
                cur = hit;
            }
            else
            {
                bool done = false;
                try { ((InvokePattern)hit.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); done = true; } catch { }
                if (!done) { try { ((SelectionItemPattern)hit.GetCurrentPattern(SelectionItemPattern.Pattern)).Select(); done = true; } catch { } }
                if (!done) { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
            }
        }
        return true;
    }

    public static void ParkCorner() { var wa = Screen.PrimaryScreen.WorkingArea; SetCursorPos(wa.Left + 3, wa.Bottom - 3); }
    [DllImport("user32.dll")] static extern bool RegisterShellHookWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool DeregisterShellHookWindow(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int RegisterWindowMessage(string s);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int PrivateExtractIcons(string file, int idx, int cx, int cy, IntPtr[] icons, int[] ids, int n, int flags);
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr LoadIcon(IntPtr inst, IntPtr name);
    [DllImport("user32.dll", EntryPoint = "GetClassLongPtrW")] static extern IntPtr GetClassLongPtr(IntPtr h, int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string cls, string title);

    class HookForm : Form
    {
        public int Msg;
        protected override void WndProc(ref Message m)
        {
            if (Msg != 0 && m.Msg == Msg)
            {
                int code = (int)(m.WParam.ToInt64() & 0xFFFF);
                if (code == 0x8006) lock (Flashes) Flashes.Add(HookSw.ElapsedMilliseconds + "|" + m.LParam.ToInt64());
            }
            base.WndProc(ref m);
        }
    }
    static HookForm hook;
    static readonly List<string> Flashes = new List<string>();
    static Stopwatch HookSw = new Stopwatch();

    public static bool HookStart()
    {
        if (hook != null) return true;
        var ready = new ManualResetEvent(false); bool ok = false;
        var t = new Thread(() =>
        {
            try
            {
                hook = new HookForm();
                var hh = hook.Handle;
                hook.Msg = RegisterWindowMessage("SHELLHOOK");
                ok = RegisterShellHookWindow(hh);
            }
            catch { ok = false; }
            ready.Set();
            if (ok) Application.Run();
        });
        t.IsBackground = true; t.SetApartmentState(ApartmentState.STA); t.Start();
        ready.WaitOne(3000);
        HookSw.Restart();
        return ok;
    }

    public static void HookClear() { lock (Flashes) Flashes.Clear(); }

    public static string[] HookFlashes(int pid)
    {
        var res = new List<string>();
        lock (Flashes) foreach (var f in Flashes) { var a = f.Split('|'); var h = new IntPtr(long.Parse(a[1])); if (pid == 0 || PidOf(h) == pid) res.Add(a[0] + "|" + Title(h)); }
        return res.ToArray();
    }

    public static void HookStop()
    {
        if (hook == null) return;
        try { hook.Invoke((MethodInvoker)(() => { DeregisterShellHookWindow(hook.Handle); hook.Close(); Application.ExitThread(); })); } catch { }
        hook = null;
    }

    static int[] IconPx(IntPtr hi, int size)
    {
        using (var ic = Icon.FromHandle(hi))
        using (var bm = ic.ToBitmap())
        using (var b2 = new Bitmap(size, size, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(b2)) { g.Clear(Color.Transparent); g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic; g.DrawImage(bm, 0, 0, size, size); }
            var px = new int[size * size];
            for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) px[y * size + x] = b2.GetPixel(x, y).ToArgb();
            return px;
        }
    }

    static int[] ExeIcon(string exe, int size)
    {
        var hs = new IntPtr[1]; var ids = new int[1];
        if (PrivateExtractIcons(exe, 0, size, size, hs, ids, 1, 0) < 1 || hs[0] == IntPtr.Zero) return null;
        try { return IconPx(hs[0], size); } finally { DestroyIcon(hs[0]); }
    }

    static int[] GenericIcon(int size) { var h = LoadIcon(IntPtr.Zero, new IntPtr(32512)); return h == IntPtr.Zero ? null : IconPx(h, size); }

    static double Diff(int[] a, int[] b)
    {
        double s = 0; int n = 0;
        for (int i = 0; i < a.Length; i++)
        {
            int aa = (a[i] >> 24) & 255, ba = (b[i] >> 24) & 255;
            if (aa < 128 && ba < 128) continue;
            if ((aa < 128) != (ba < 128)) { s += 255; n++; continue; }
            s += (Math.Abs(((a[i] >> 16) & 255) - ((b[i] >> 16) & 255)) + Math.Abs(((a[i] >> 8) & 255) - ((b[i] >> 8) & 255)) + Math.Abs((a[i] & 255) - (b[i] & 255))) / 3.0; n++;
        }
        return n == 0 ? 255 : s / n;
    }

    public static string WinIcon(IntPtr h, string exe)
    {
        var parts = new List<string>();
        int[][] q = { new[] { 1, 0 }, new[] { 0, 0 }, new[] { 2, 0 }, new[] { -14, 1 }, new[] { -34, 1 } };
        string[] nm = { "큰", "작은", "작은2", "클래스", "클래스작은" };
        for (int k = 0; k < q.Length; k++)
        {
            IntPtr hi = IntPtr.Zero;
            if (q[k][1] == 0) { IntPtr r; SendMessageTimeout(h, 0x7Fu, new IntPtr(q[k][0]), IntPtr.Zero, 2u, 1000u, out r); hi = r; }
            else hi = GetClassLongPtr(h, q[k][0]);
            if (hi == IntPtr.Zero) { parts.Add(nm[k] + "=없음"); continue; }
            try
            {
                var a = IconPx(hi, 32); var e = ExeIcon(exe, 32); var g = GenericIcon(32);
                int op = 0; foreach (var c in a) if (((c >> 24) & 255) >= 128) op++;
                parts.Add(string.Format("{0}=있음(불투명 {1}/1024 · exe 아이콘과 차이 {2:F0} · 기본 빈 아이콘과 차이 {3:F0})", nm[k], op, e == null ? -1 : Diff(a, e), g == null ? -1 : Diff(a, g)));
            }
            catch (Exception ex) { parts.Add(nm[k] + "=읽기 실패 " + ex.GetType().Name); }
        }
        return string.Join(" / ", parts.ToArray());
    }

    static double BestMatch(int[] scr, int w, int ht, int[] tpl, int sz)
    {
        if (tpl == null || sz > w || sz > ht) return 255;
        double best = 255;
        for (int oy = 0; oy + sz <= ht; oy++)
            for (int ox = 0; ox + sz <= w; ox++)
            {
                double s = 0; int n = 0;
                for (int y = 0; y < sz && s / Math.Max(1, n) < best + 40; y++)
                    for (int x = 0; x < sz; x++)
                    {
                        int t = tpl[y * sz + x]; if (((t >> 24) & 255) < 200) continue;
                        int c = scr[(oy + y) * w + ox + x];
                        s += (Math.Abs(((t >> 16) & 255) - ((c >> 16) & 255)) + Math.Abs(((t >> 8) & 255) - ((c >> 8) & 255)) + Math.Abs((t & 255) - (c & 255))) / 3.0; n++;
                    }
                if (n > 0 && s / n < best) best = s / n;
            }
        return best;
    }

    public static string MatchAt(string exe, int x, int y, int w, int ht, string save)
    {
        if (w <= 0 || ht <= 0) return "255|255|0";
        var scr = Snap(x, y, w, ht);
        if (!string.IsNullOrEmpty(save))
        {
            try { using (var bm = new Bitmap(w, ht, System.Drawing.Imaging.PixelFormat.Format32bppArgb)) { for (int yy = 0; yy < ht; yy++) for (int xx = 0; xx < w; xx++) bm.SetPixel(xx, yy, Color.FromArgb(scr[yy * w + xx] | unchecked((int)0xFF000000))); bm.Save(save, System.Drawing.Imaging.ImageFormat.Png); } } catch { }
        }
        double be = 255, bg = 255; int bs = 0;
        foreach (int s0 in new[] { 16, 20, 24, 32 })
        {
            int sz = (int)Math.Round(s0 * (Scale > 0 ? Scale : 1));
            double d = BestMatch(scr, w, ht, ExeIcon(exe, sz), sz); if (d < be) { be = d; bs = sz; }
            double d2 = BestMatch(scr, w, ht, GenericIcon(sz), sz); if (d2 < bg) bg = d2;
        }
        return string.Format("{0:F0}|{1:F0}|{2}", be, bg, bs);
    }

    public static int[] TaskbarButton(string part)
    {
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null); if (tw == IntPtr.Zero) return null;
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                string n = ""; try { n = e.Current.Name; } catch { }
                if (!(n == part || n.StartsWith(part + " - "))) continue;
                var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Width < 8) continue;
                return new int[] { (int)r.Left, (int)r.Top, (int)r.Width, (int)r.Height };
            }
        }
        catch { }
        return null;
    }

    public static string TrayNames(string part)
    {
        var res = new List<string>();
        foreach (var cls in new[] { "Shell_TrayWnd", "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n.IndexOf(part, StringComparison.OrdinalIgnoreCase) >= 0) res.Add(cls + ":" + e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ":" + n);
                }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }

    public static int[] AltTabItem(string part)
    {
        try
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
            {
                string cls = ""; try { cls = w.Current.ClassName; } catch { }
                if (cls != "XamlExplorerHostIslandWindow" && cls != "MultitaskingViewFrame" && cls != "TaskSwitcherWnd" && cls != "ForegroundStaging") continue;
                foreach (AutomationElement e in w.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n != part) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                    return new int[] { (int)r.Left, (int)r.Top, (int)r.Width, (int)r.Height };
                }
            }
        }
        catch { }
        return null;
    }

    public static string DiagTop()
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
            {
                string cls = "", n = ""; try { cls = w.Current.ClassName; n = w.Current.Name; } catch { }
                if (cls.IndexOf("Xaml", StringComparison.OrdinalIgnoreCase) < 0 && cls.IndexOf("Task", StringComparison.OrdinalIgnoreCase) < 0 && cls.IndexOf("Multitask", StringComparison.OrdinalIgnoreCase) < 0) continue;
                var items = new List<string>();
                try { foreach (AutomationElement e in w.FindAll(TreeScope.Descendants, Condition.TrueCondition)) { string en = ""; try { en = e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ":" + e.Current.Name; } catch { } if (en.EndsWith(":")) continue; items.Add(en); if (items.Count >= 6) break; } } catch { }
                res.Add(cls + "('" + n + "') [" + string.Join(", ", items.ToArray()) + "]");
            }
        }
        catch { }
        return string.Join(" / ", res.ToArray());
    }

    public static string TaskbarNames()
    {
        var res = new List<string>();
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null); if (tw == IntPtr.Zero) return "(작업 표시줄 창 없음)";
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            { string n = ""; try { n = e.Current.Name; } catch { } if (n.Length > 0) res.Add(n); if (res.Count >= 15) break; }
        }
        catch { }
        return string.Join(" / ", res.ToArray());
    }

    static void KeyX(byte vk, bool down, bool ext) { keybd_event(vk, 0, (ext ? 1u : 0u) | (down ? 0u : 2u), UIntPtr.Zero); }

    public static void WinAltS() { KeyX(0x5B, true, true); KeyX(0x12, true, false); Wait(60); KeyX(0x53, true, false); KeyX(0x53, false, false); Wait(60); KeyX(0x12, false, false); KeyX(0x5B, false, true); }
    public static void AltDown() { KeyX(0x12, true, false); }
    public static void AltUp() { KeyX(0x12, false, false); }
    public static void TapKey(byte vk) { KeyX(vk, true, false); Wait(40); KeyX(vk, false, false); }
    [DllImport("user32.dll", EntryPoint = "RegisterHotKey")] static extern bool HkReg(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll", EntryPoint = "UnregisterHotKey")] static extern bool HkUnreg(IntPtr h, int id);
    [DllImport("user32.dll", EntryPoint = "GetMessageW")] static extern int HkGetMsg(out HkMsg m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll", EntryPoint = "PostThreadMessageW")] static extern bool HkPost(uint tid, uint msg, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct HkMsg { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

    static Thread hkThread; static uint hkTid; static int hkOk = -1; static int hkHits;

    public static int HoldHotkey()
    {
        if (hkThread != null) return hkOk;
        hkOk = -1; hkHits = 0;
        var ready = new ManualResetEvent(false);
        hkThread = new Thread(() =>
        {
            hkTid = GetCurrentThreadId();
            HkMsg m;
            hkOk = HkReg(IntPtr.Zero, 0x7A11, 0x0001 | 0x0008 | 0x4000, 0x53) ? 1 : 0;
            ready.Set();
            while (HkGetMsg(out m, IntPtr.Zero, 0, 0) > 0) { if (m.message == 0x0312) hkHits++; }
            if (hkOk == 1) HkUnreg(IntPtr.Zero, 0x7A11);
        });
        hkThread.IsBackground = true; hkThread.Start();
        ready.WaitOne(3000);
        return hkOk;
    }

    public static int HotkeyHits() { return hkHits; }

    public static void ReleaseHotkey()
    {
        if (hkThread == null) return;
        HkPost(hkTid, 0x0012, IntPtr.Zero, IntPtr.Zero);
        hkThread.Join(3000);
        hkThread = null;
    }

    static Form tf; static Thread tfThread; static IntPtr tfH;

    public static IntPtr TestForm(string title)
    {
        if (tf != null) return tfH;
        var ready = new ManualResetEvent(false);
        tfThread = new Thread(() =>
        {
            tf = new Form(); tf.Text = title; tf.StartPosition = FormStartPosition.Manual;
            var wa = Screen.PrimaryScreen.WorkingArea;
            tf.Location = new Point(wa.Left + 80, wa.Top + 80); tf.Size = new Size(560, 340);
            var tb = new TextBox(); tb.Multiline = true; tb.Dock = DockStyle.Fill; tf.Controls.Add(tb);
            tf.Shown += (s, e) => { tfH = tf.Handle; ready.Set(); };
            Application.Run(tf);
        });
        tfThread.IsBackground = true; tfThread.SetApartmentState(ApartmentState.STA); tfThread.Start();
        ready.WaitOne(5000);
        return tfH;
    }

    public static void TestFormClose()
    {
        if (tf == null) return;
        try { tf.Invoke((MethodInvoker)(() => tf.Close())); } catch { }
        tfThread.Join(3000); tf = null; tfH = IntPtr.Zero;
    }

    public static IntPtr FgHwnd() { return GetForegroundWindow(); }
    public static bool Iconic(IntPtr h) { return IsIconic(h); }
    public static void ShowWin(IntPtr h, int cmd) { ShowWindow(h, cmd); }

    public static string SelInfo()
    {
        string fid = "", sel = "", full = "";
        try { var f = AutomationElement.FocusedElement; fid = f.Current.ProcessId + ":" + f.Current.AutomationId; } catch { }
        try { full = ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { }
        try
        {
            var tp = (TextPattern)SearchEl.GetCurrentPattern(TextPattern.Pattern);
            var rs = tp.GetSelection();
            sel = rs.Length > 0 ? rs[0].GetText(-1) : "";
        }
        catch { sel = "(읽지 못함)"; }
        string sid = ""; try { sid = SearchEl.Current.ProcessId + ":" + SearchEl.Current.AutomationId; } catch { }
        return (fid == sid ? "1" : "0") + "|" + fid + "|" + sel.Replace("|", "/") + "|" + full.Replace("|", "/");
    }

    static List<AutomationElement> Level0(AutomationElement cur)
    {
        var res = new List<AutomationElement>();
        foreach (AutomationElement it in cur.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem)))
        {
            try { if (it.Current.IsOffscreen) continue; var r = it.Current.BoundingRectangle; if (r.IsEmpty || r.Height < 4) continue; res.Add(it); } catch { }
        }
        res.Sort((x, y) => { double tx = 0, ty = 0; try { tx = x.Current.BoundingRectangle.Top; ty = y.Current.BoundingRectangle.Top; } catch { } return tx.CompareTo(ty); });
        return res;
    }

    static AutomationElement MenuOpen(int pid, IntPtr main)
    {
        menuPid = pid; menuMain = main;
        var b = El("MenuDropdownButton"); if (b == null) return null;
        try { ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { ClickId("MenuDropdownButton"); }
        return WaitMenu(pid, main, 2500);
    }

    static int menuPid; static IntPtr menuMain;
    static void MenuClose() { for (int i = 0; i < 3 && Popups(menuPid, menuMain).Count > 0; i++) { Press(0x1B, false); Wait(200); } }
    public static bool MenuOpenOnly(int pid, IntPtr main) { return MenuOpen(pid, main) != null; }
    public static void MenuCloseOld() { Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(200); }
    public static int PopupCount(int pid, IntPtr main) { return Popups(pid, main).Count; }

    static List<string> NamesIn(int pid, IntPtr main, AutomationElement cur)
    {
        var res = new List<string>();
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; double t = 0; try { n = e.Current.Name; t = e.Current.BoundingRectangle.Top; } catch { continue; }
                    if (string.IsNullOrEmpty(n)) continue;
                    res.Add(n + "\t" + (int)t);
                }
            }
            catch { }
        }
        return res;
    }

    public static string[] MenuTop(int pid, IntPtr main)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var res = new List<string>();
        foreach (var it in Level0(cur)) { string n = ""; try { n = it.Current.Name; } catch { } if (string.IsNullOrEmpty(n)) { try { var tx = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (tx != null) n = tx.Current.Name; } catch { } } res.Add(n); }
        MenuClose();
        return res.ToArray();
    }

    static bool Expand(AutomationElement it)
    {
        try { ((ExpandCollapsePattern)it.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand(); } catch { var r = it.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
        Wait(600);
        return true;
    }

    static void Activate(AutomationElement hit)
    {
        bool done = false;
        try { ((InvokePattern)hit.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); done = true; } catch { }
        if (!done) { try { ((SelectionItemPattern)hit.GetCurrentPattern(SelectionItemPattern.Pattern)).Select(); done = true; } catch { } }
        if (!done) { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
    }

    public static bool MenuIdx(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        Activate(l0[idx]); return true;
    }

    public static string[] SubNames(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return new string[0]; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var items = new List<KeyValuePair<int, string>>(); var seen = new HashSet<string>();
        foreach (var s in NamesIn(pid, main, cur)) { var a = s.Split('\t'); if (before.Contains(a[0]) || seen.Contains(a[0])) continue; seen.Add(a[0]); items.Add(new KeyValuePair<int, string>(int.Parse(a[1]), a[0])); }
        items.Sort((a, b) => a.Key.CompareTo(b.Key));
        MenuClose();
        var res = new List<string>(); foreach (var kv in items) res.Add(kv.Value);
        return res.ToArray();
    }

    public static bool MenuSub(int pid, IntPtr main, int idx, string name)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        Expand(l0[idx]);
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; try { n = e.Current.Name; } catch { continue; }
                    if (n != name) continue;
                    var c = Clickable(e);
                    try { if (Automation.Compare(c, l0[idx])) continue; } catch { }
                    Activate(c); return true;
                }
            }
            catch { }
        }
        MenuClose(); return false;
    }

    static List<KeyValuePair<int, AutomationElement>> LangGroups(int pid, IntPtr main, AutomationElement cur, HashSet<string> before)
    {
        var all = new List<KeyValuePair<int, AutomationElement>>();
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; int t = 0; try { n = e.Current.Name; if (e.Current.IsOffscreen) continue; t = (int)e.Current.BoundingRectangle.Top; } catch { continue; }
                    if (string.IsNullOrEmpty(n) || before.Contains(n) || n == "\u2713" || n.Trim().Length < 2) continue;
                    all.Add(new KeyValuePair<int, AutomationElement>(t, e));
                }
            }
            catch { }
        }
        all.Sort((x, y) => x.Key.CompareTo(y.Key));
        var res = new List<KeyValuePair<int, AutomationElement>>();
        foreach (var kv in all) { if (res.Count > 0 && Math.Abs(res[res.Count - 1].Key - kv.Key) <= 6) continue; res.Add(kv); }
        return res;
    }

    public static string[] LangRows(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return new string[0]; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var g = LangGroups(pid, main, cur, before);
        var res = new List<string>(); foreach (var kv in g) { string n = ""; try { n = kv.Value.Current.Name; } catch { } res.Add(n); }
        MenuClose();
        return res.ToArray();
    }

    public static bool LangPick(int pid, IntPtr main, int idx, int k)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var g = LangGroups(pid, main, cur, before);
        if (k < 0 || k >= g.Count) { MenuClose(); return false; }
        Activate(Clickable(g[k].Value)); return true;
    }

    public static IntPtr NewPopup(int pid, IntPtr main, IntPtr[] before)
    {
        var set = new HashSet<IntPtr>(before);
        foreach (var h in Popups(pid, main)) if (!set.Contains(h)) return h;
        return IntPtr.Zero;
    }

    public static IntPtr[] PopupArr(int pid, IntPtr main) { return Popups(pid, main).ToArray(); }

    public static int[] TrayIcon(string part, bool openOverflow)
    {
        foreach (var cls in new[] { "Shell_TrayWnd", "TopLevelWindowForOverflowXamlIsland", "NotifyIconOverflowWindow" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero || !IsWindowVisible(tw)) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n.IndexOf(part, StringComparison.OrdinalIgnoreCase) < 0) continue;
                    try { if (e.Current.IsOffscreen) continue; } catch { }
                    if (n.IndexOf("실행 중인 창") >= 0 || n.IndexOf("running window", StringComparison.OrdinalIgnoreCase) >= 0 || n.StartsWith(part + " - ")) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Width < 4) continue;
                    return new int[] { (int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2), cls == "Shell_TrayWnd" ? 0 : 1 };
                }
            }
            catch { }
        }
        if (!openOverflow) return null;
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null);
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                string n = ""; try { n = e.Current.Name; } catch { }
                if (n.IndexOf("숨겨진 아이콘") < 0 && n.IndexOf("Hidden Icons", StringComparison.OrdinalIgnoreCase) < 0 && n.IndexOf("hidden icons", StringComparison.OrdinalIgnoreCase) < 0) continue;
                var r = e.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); Wait(900);
                return TrayIcon(part, false);
            }
        }
        catch { }
        return null;
    }

    public static string TrayDiag()
    {
        var res = new List<string>();
        foreach (var cls in new[] { "Shell_TrayWnd", "TopLevelWindowForOverflowXamlIsland" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                { string n = ""; try { n = e.Current.Name; } catch { } if (n.Length > 0) res.Add(n); if (res.Count > 30) break; }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }
    public static string InkInfo(int x, int y, int w, int ht)
    {
        if (w <= 0 || ht <= 0) return "0|0|0|0|0|0";
        var px = Snap(x, y, w, ht);
        var cnt = new Dictionary<int, int>();
        foreach (var c in px) { int k = c & 0xF0F0F0; int v; cnt.TryGetValue(k, out v); cnt[k] = v + 1; }
        int bgk = 0, best = -1; foreach (var kv in cnt) if (kv.Value > best) { best = kv.Value; bgk = kv.Key; }
        int br = (bgk >> 16) & 255, bgc = (bgk >> 8) & 255, bb = bgk & 255;
        int l = w, t = ht, r = -1, bo = -1;
        var rowInk = new bool[ht]; var rowL = new int[ht]; var rowR = new int[ht];
        for (int yy = 0; yy < ht; yy++)
        {
            rowL[yy] = w; rowR[yy] = -1;
            for (int xx = 0; xx < w; xx++)
            {
                int c = px[yy * w + xx];
                int d = Math.Abs(((c >> 16) & 255) - br) + Math.Abs(((c >> 8) & 255) - bgc) + Math.Abs((c & 255) - bb);
                if (d < 96) continue;
                rowInk[yy] = true; if (xx < rowL[yy]) rowL[yy] = xx; if (xx > rowR[yy]) rowR[yy] = xx;
                if (xx < l) l = xx; if (xx > r) r = xx; if (yy < t) t = yy; if (yy > bo) bo = yy;
            }
        }
        if (r < 0) return "0|0|0|0|0|0";
        int lines = 0, sum = 0, gap = 9, ll = w, lr = -1;
        for (int yy = 0; yy <= ht; yy++)
        {
            bool ink = yy < ht && rowInk[yy];
            if (ink) { if (gap >= 2 && lr >= 0) { lines++; sum += lr - ll + 1; ll = w; lr = -1; } gap = 0; if (rowL[yy] < ll) ll = rowL[yy]; if (rowR[yy] > lr) lr = rowR[yy]; }
            else gap++;
        }
        if (lr >= 0) { lines++; sum += lr - ll + 1; }
        return (x + l) + "|" + (y + t) + "|" + (x + r) + "|" + (y + bo) + "|" + lines + "|" + sum;
    }

    public static string FontOf(IntPtr h, string id)
    {
        try
        {
            var e = ByIdIn(h, id);
            var tp = (TextPattern)e.GetCurrentPattern(TextPattern.Pattern);
            var n = tp.DocumentRange.GetAttributeValue(TextPattern.FontNameAttribute);
            var s = tp.DocumentRange.GetAttributeValue(TextPattern.FontSizeAttribute);
            return n + "|" + Convert.ToDouble(s);
        }
        catch { return ""; }
    }

    public static int MeasureW(string text, string font, double pt)
    {
        try { using (var f = new Font(font, (float)pt)) return TextRenderer.MeasureText(text, f, Size.Empty, TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Width; } catch { return -1; }
    }
    public static void RightClickAt(int x, int y) { SetCursorPos(x, y); Wait(60); mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero); Wait(40); mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero); }

    public static string[] TrayItems(int pid, IntPtr main)
    {
        var res = new List<KeyValuePair<double, string>>();
        foreach (var h in WinsOfPid(pid))
        {
            if (h == main) continue;
            try
            {
                foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem)))
                {
                    try
                    {
                        if (e.Current.IsOffscreen) continue;
                        var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Height < 4) continue;
                        res.Add(new KeyValuePair<double, string>(r.Left * 0.001 + r.Top * 10, e.Current.Name + "\t" + (e.Current.IsEnabled ? "1" : "0") + "\t" + (int)(r.Left + r.Width / 2) + "\t" + (int)(r.Top + r.Height / 2) + "\t" + (int)r.Left));
                    }
                    catch { }
                }
            }
            catch { }
        }
        res.Sort((a, b) => a.Key.CompareTo(b.Key));
        var o = new List<string>(); var seen = new HashSet<string>();
        foreach (var kv in res) { var f = kv.Value.Split('\t'); string key = f[0] + "|" + f[2] + "|" + f[3]; if (seen.Contains(key)) continue; seen.Add(key); o.Add(kv.Value); }
        return o.ToArray();
    }

    public static string HistoryTexts(int pid, IntPtr main)
    {
        var res = new List<string>();
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var list = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (list == null) continue;
                foreach (AutomationElement it in list.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
                {
                    var parts = new List<string>();
                    foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text))) { try { parts.Add(t.Current.Name); } catch { } }
                    int nb = 0; try { nb = it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)).Count; } catch { }
                    res.Add(string.Join(" ", parts.ToArray()) + "(단추 " + nb + ")");
                }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }

    public static bool OverflowOpen() { var h = FindWindowW("TopLevelWindowForOverflowXamlIsland", null); return h != IntPtr.Zero && IsWindowVisible(h); }
    public static string[] LangGeo(int pid, IntPtr main, int idx)
    {
        var res = new List<string>();
        var cur = MenuOpen(pid, main); if (cur == null) return res.ToArray();
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return res.ToArray(); }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        var seen = new HashSet<string>();
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    try
                    {
                        string n = e.Current.Name; if (string.IsNullOrEmpty(n) || before.Contains(n) || e.Current.IsOffscreen) continue;
                        var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                        string t = e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "");
                        string line = t + "\t" + n + "\t" + (int)r.Left + "\t" + (int)r.Top + "\t" + (int)r.Right + "\t" + (int)r.Bottom;
                        if (seen.Add(line)) res.Add(line);
                    }
                    catch { }
                }
            }
            catch { }
        }
        MenuClose();
        return res.ToArray();
    }

    public static string[] ContextNames(int pid, IntPtr main, int slot)
    {
        var res = new List<string>();
        RightSlot(slot);
        var m = WaitMenu(pid, main, 2500);
        if (m != null)
        {
            try { foreach (AutomationElement it in m.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem))) { string n = ""; try { n = it.Current.Name; } catch { } if (string.IsNullOrEmpty(n)) { try { var tx = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (tx != null) n = tx.Current.Name; } catch { } } if (!string.IsNullOrEmpty(n)) res.Add(n); } } catch { }
        }
        menuPid = pid; menuMain = main; MenuClose();
        return res.ToArray();
    }

    public static string[] AllTexts(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    if (e.Current.IsOffscreen) continue;
                    var ct = e.Current.ControlType;
                    if (ct == ControlType.ListItem || ct == ControlType.DataItem) continue;
                    string n = e.Current.Name; if (string.IsNullOrEmpty(n)) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                    res.Add(ct.ProgrammaticName.Replace("ControlType.", "") + "\t" + e.Current.AutomationId + "\t" + (int)r.Left + "\t" + (int)r.Top + "\t" + (int)r.Right + "\t" + (int)r.Bottom + "\t" + n.Replace("\t", " ").Replace("\r", " ").Replace("\n", " "));
                }
                catch { }
            }
        }
        catch { }
        return res.ToArray();
    }
    public static string HelpOf(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return null; return e.Current.HelpText ?? ""; } catch { return null; }
    }

    public static string[] ButtonTips(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                try { if (b.Current.IsOffscreen) continue; var t = b.Current.HelpText; if (string.IsNullOrEmpty(t)) continue; res.Add(b.Current.AutomationId + "\t" + t.Replace("\t", " ").Replace("\n", " ")); } catch { }
            }
        }
        catch { }
        return res.ToArray();
    }

    public static string[] HistoryTips(int pid, IntPtr main)
    {
        var res = new List<string>();
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var list = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (list == null) continue;
                var it = list.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
                if (it == null) continue;
                var bl = new List<KeyValuePair<double, string>>();
                foreach (AutomationElement b in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                { try { bl.Add(new KeyValuePair<double, string>(b.Current.BoundingRectangle.Left, b.Current.HelpText ?? "")); } catch { } }
                bl.Sort((x, y) => x.Key.CompareTo(y.Key));
                foreach (var kv in bl) res.Add(kv.Value);
                return res.ToArray();
            }
            catch { }
        }
        return res.ToArray();
    }

    public static bool CtxClick(int pid, IntPtr main, int slot, string id)
    {
        RightSlot(slot);
        var m = WaitMenu(pid, main, 2500);
        if (m == null) return false;
        AutomationElement it = null;
        try { it = m.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { }
        if (it == null) { menuPid = pid; menuMain = main; MenuClose(); return false; }
        try { ((InvokePattern)it.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { var r = it.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); return true; }
    }

    public static string[] DlgButtons(IntPtr h)
    {
        var bl = new List<KeyValuePair<double, string>>();
        try { foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button))) { try { if (b.Current.IsOffscreen) continue; bl.Add(new KeyValuePair<double, string>(b.Current.BoundingRectangle.Left, b.Current.Name + "\t" + b.Current.AutomationId)); } catch { } } } catch { }
        bl.Sort((x, y) => x.Key.CompareTo(y.Key));
        var res = new List<string>(); foreach (var kv in bl) res.Add(kv.Value);
        return res.ToArray();
    }

    public static bool DlgPress(IntPtr h, int index)
    {
        var bl = new List<KeyValuePair<double, AutomationElement>>();
        try { foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button))) { try { if (b.Current.IsOffscreen) continue; bl.Add(new KeyValuePair<double, AutomationElement>(b.Current.BoundingRectangle.Left, b)); } catch { } } } catch { }
        bl.Sort((x, y) => x.Key.CompareTo(y.Key));
        if (index < 0 || index >= bl.Count) return false;
        try { ((InvokePattern)bl[index].Value.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { return false; }
    }
}
'@
}
catch {
    $ErrorActionPreference = $eap0
    Write-Host "[스크립트 문제] 스크립트 안의 C# 부분이 컴파일되지 않아 시작하지 않음 - 이 출력을 보내 주세요"
    @($_.Exception.Message -split "`r?`n" | Where-Object { $_ -match 'error|오류|형식|\.cs\(' } | Select-Object -First 5) | ForEach-Object { Write-Host "    $_" }
    return
}
$ErrorActionPreference = $eap0
if (-not ('Drv' -as [type])) { Write-Host "[스크립트 문제] Drv 형식을 불러오지 못해 시작하지 않음"; return }



Add-Type -AssemblyName System.Windows.Forms

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) { if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" } }
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}' / 떠 있는 창 {3}" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle(), [Drv]::PopupList($pid0, $hwnd))
}
function Go { return ($script:tool -eq 0) }
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function Hist {
    for ($i = 0; $i -lt 10; $i++) {
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; $script:histOk = $true; return @($j.SearchHistory | Where-Object { $_ }) } catch { Start-Sleep -Milliseconds 200 }
    }
    $script:histOk = $false
    return @()
}
function GetSort { try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json; return "$($j.SortColumn)/$($j.SortAscending)" } catch { return '?' } }
function CloseHist {
    for ($i = 0; $i -lt 5; $i++) {
        if (-not [Drv]::HistoryOpen($pid0, $hwnd)) { return $true }
        if ($i -lt 2) { [Drv]::Press(0x1B, $false) } else { [Drv]::ClickId('FooterText') }
        [Drv]::Wait(400)
    }
    return (-not [Drv]::HistoryOpen($pid0, $hwnd))
}
function Search([string]$q) {
    [void][Drv]::Fg($hwnd)
    if ([Drv]::GetSearch()) { [void][Drv]::SetSearch(''); [Drv]::Wait(800) }
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 30000) { [Drv]::Wait(40); $t = [Drv]::FooterText(); if ($t -ne $prev -and $t -match '개\s*결과' -and $t -match 'ms\)') { [Drv]::Wait(800); [Drv]::Init($hwnd); [void][Drv]::ScrollTop(); [Drv]::Wait(500); [void](CloseHist); return $true } }
    return $false
}

function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '개 선택') { return 0 }; return (Num $t) }
function Lits { [Drv]::Park(); [Drv]::Wait(250); return (@([Drv]::Lit()) -join ',') }
function RowsTxt([string]$s) { if (-not $s) { return '없음' }; return ((($s -split ',') | ForEach-Object { [int]$_ + 1 }) -join ',') + '번째 줄' }
function Gap0 { [Drv]::Wait([Drv]::ClickGap) }
function Click([int]$k) { [void][Drv]::Fg($hwnd); [Drv]::ClickSlot($k, $false); Gap0 }
function CtrlClick([int]$k) { [void][Drv]::Fg($hwnd); [Drv]::ClickSlot($k, $true); Gap0 }
function ShiftClick([int]$k) { [void][Drv]::Fg($hwnd); [Drv]::ShiftClickSlot($k); Gap0 }
function WaitSel([int]$want, [int]$ms = 3000) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) { if ((SelCount) -eq $want) { break }; [Drv]::Wait(30) }
    [Drv]::Wait(200)
    return (SelCount)
}
function Unsel {
    if ((SelCount) -gt 0 -or [Drv]::SelUia() -gt 0 -or (Lits)) {
        [void][Drv]::ScrollTop(); [Drv]::Wait(300); Click 0
        if ([Drv]::FocusId() -like '(ListItem*') { [Drv]::Press(0x1B, $false); [Drv]::Wait(500) }
    }
    [void](CloseHist)
}
function Clip {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 6000) {
        [Drv]::Wait(150)
        $c = Get-Clipboard -Raw
        if ($c -and $c -ne $Mark0) { return $c }
    }
    return $null
}
function Lines([string]$c) { if (-not $c) { return @() }; return @($c -split "`r?`n" | Where-Object { $_ -ne '' }) }
function CloseDlgs {
    for ($i = 0; $i -lt 3; $i++) {
        $h = [Drv]::FindAsk($pid0, $hwnd); if ($h -eq [IntPtr]::Zero) { $h = [Drv]::FindInput($pid0, $hwnd) }
        if ($h -eq [IntPtr]::Zero) { return }
        [void][Drv]::CancelConfirm($h, $pid0, $hwnd)
    }
}


function Menu([int]$k, [string]$item) {
    [void][Drv]::Fg($hwnd)
    [Drv]::RightSlot($k)
    $m = [Drv]::WaitMenu($pid0, $hwnd, 2000)
    if (-not $m) { return ("우클릭 메뉴가 뜨지 않음 (앱의 창: {0})" -f (AppPops)) }
    if (-not [Drv]::ClickMenuItem($m, $item)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(300); return "메뉴에서 '$item' 를 찾지 못함" }
    [Drv]::Park()
    return ''
}
function AppPops { $l = @([Drv]::Popups($pid0, $hwnd) | ForEach-Object { [Drv]::Info($_) }); if ($l.Count -eq 0) { return '없음' }; return ($l -join ' / ') }
function StrayDlgs { return @([Drv]::Popups($pid0, $hwnd) | Where-Object { [Drv]::Info($_) -like '#32770*' }) }
function Want([int]$k) { if (-not $Only) { return $true }; return (@($Only -split '[,\s]+' | Where-Object { $_ }) -contains "$k") }
function Back { [Drv]::Wait(600); [void][Drv]::Fg($hwnd); [Drv]::Wait(300) }
function NMs {
    $a = @()
    for ($i = 0; $i -lt 5; $i++) {
        [void][Drv]::SetSearch('')
        [Drv]::Wait(400)
        [void][Drv]::SetSearch('n')
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 8000 -and [Drv]::FooterText() -notmatch '개 결과 \((\d+)ms\)') { [Drv]::Wait(30) }
        $m = [regex]::Match([Drv]::FooterText(), '\((\d+)ms\)'); if ($m.Success) { $a += [int]$m.Groups[1].Value }
        [Drv]::Wait(300)
    }
    [void](CloseHist)
    $s = @($a | Sort-Object); if ($s.Count -eq 0) { return -1 }; return $s[[int][math]::Floor(($s.Count - 1) / 2)]
}
function Procs { return @(Get-Process HdrTracer -ErrorAction SilentlyContinue) }
function ExitApp {
    $name = [Drv]::ExitByMenu($pid0, $hwnd)
    if ($null -eq $name) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ((Procs).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
    return (Procs).Count -eq 0
}
function LaunchWait {
    Start-Process -FilePath $exe
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 30) {
        $x = Procs | Where-Object { $_.MainWindowHandle -ne 0 -and [Drv]::Vis($_.MainWindowHandle) } | Select-Object -First 1
        if ($x) {
            $script:hwnd = $x.MainWindowHandle; $script:pid0 = $x.Id
            [Drv]::SetMain($x.MainWindowHandle)
            $s2 = [Diagnostics.Stopwatch]::StartNew()
            do { [Drv]::Init($x.MainWindowHandle); if ([Drv]::SearchEl -and [Drv]::Footer) { return $x }; [Drv]::Wait(150) } while ($s2.ElapsedMilliseconds -lt 10000)
            return $null
        }
        Start-Sleep -Milliseconds 100
    }
    return $null
}
function Recycle([string]$path) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
function BinItem([string]$path) {
    $d = Split-Path $path -Parent; $n = Split-Path $path -Leaf
    try {
        $sh = New-Object -ComObject Shell.Application
        foreach ($it in @($sh.NameSpace(10).Items())) {
            $from = $null; try { $from = $it.ExtendedProperty('System.Recycle.DeletedFrom') } catch { }
            if ($from -and $from.TrimEnd('\') -eq $d.TrimEnd('\') -and ($it.Name -eq $n -or $it.Name -eq [IO.Path]::GetFileNameWithoutExtension($n))) { return $it }
        }
    } catch { }
    return $null
}
function Restore([string]$path) {
    $it = BinItem $path
    if (-not $it) { return '휴지통에 없음' }
    $rp = $it.Path
    try { $it.InvokeVerb('undelete') } catch { }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000 -and -not (Test-Path -LiteralPath $path)) { [Drv]::Wait(100) }
    if (Test-Path -LiteralPath $path) { return '휴지통의 복원 명령' }
    try {
        Move-Item -LiteralPath $rp -Destination $path -Force -ErrorAction Stop
        $ip = Join-Path (Split-Path $rp -Parent) ('$I' + (Split-Path $rp -Leaf).Substring(2))
        Remove-Item -LiteralPath $ip -Force -ErrorAction SilentlyContinue
        return '휴지통 파일을 원래 자리로 옮김'
    } catch { return "복원 실패: $($_.Exception.Message)" }
}

function WaitReady2([double]$limit) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $banner = $false
    while ($sw.Elapsed.TotalSeconds -lt $limit) {
        $shown = [Drv]::Shown('StatusText'); if ($shown) { $banner = $true }
        if ([Drv]::SearchEnabled() -and -not $shown -and ($banner -or $sw.Elapsed.TotalSeconds -gt 3)) { break }
        [Drv]::Wait(100)
    }
    return [pscustomobject]@{ Ready = ([Drv]::SearchEnabled() -and -not [Drv]::Shown('StatusText')); Banner = $banner; Sec = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
}
function J { for ($i = 0; $i -lt 10; $i++) { try { return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) } catch { Start-Sleep -Milliseconds 200 } }; return $null }
function JKey([string]$pat) { $j = J; if (-not $j) { return $null }; $pr = @($j.PSObject.Properties | Where-Object { $_.Name -match $pat }) | Select-Object -First 1; if ($pr) { return [pscustomobject]@{ Name = $pr.Name; Value = $pr.Value } } else { return $null } }
function T([long]$ms) { if ($ms -lt 0) { return '시간 안에 안 됨' } else { return ("{0:N1}초" -f ($ms / 1000.0)) } }
function Open([string]$how = 'key') {
    $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { return $h }
    if ($how -eq 'menu') {
        [void][Drv]::Fg($hwnd)
        if (-not [Drv]::MenuPath($pid0, $hwnd, @('설정|Settings'))) { return [IntPtr]::Zero }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 4000) { $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { [Drv]::Wait(400); return $h }; [Drv]::Wait(100) }
        return [IntPtr]::Zero
    }
    return [Drv]::OpenSettings($pid0, $hwnd, 4000)
}
function Ok([IntPtr]$h) { $sw = [Diagnostics.Stopwatch]::StartNew(); [void][Drv]::InvokeIn($h, 'OkButton'); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::Wait(100) }; [void][Drv]::Fg($hwnd); return $sw }
function Cancel([IntPtr]$h) { [void][Drv]::InvokeIn($h, 'CloseButton'); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::Wait(100) }; if ([Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::CloseWin($h); [Drv]::Wait(500) }; [void][Drv]::Fg($hwnd) }
function SetT([string]$id, [bool]$on) { $h = Open; if ($h -eq [IntPtr]::Zero) { return $null }; $was = [Drv]::GetCheck($h, $id); if (-not [Drv]::SetCheck($h, $id, $on)) { Cancel $h; return $null }; $sw = Ok $h; return [pscustomobject]@{ Was = $was; Sw = $sw } }

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$bak = Join-Path $env:TEMP 'hdr_lang2_settings_backup.json'
$exe = $null; try { $exe = $p.MainModule.FileName } catch { }; if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$pid0 = $p.Id

$script:openLog = @(); $script:openOk = 0; $script:openStage = '시작 전' 
function Lay([IntPtr]$h) { return @([Drv]::Layout($h) | ForEach-Object { $a = $_ -split '\|', 7; [pscustomobject]@{ Id = $a[0]; Type = $a[1]; L = [int]$a[2]; T = [int]$a[3]; R = [int]$a[4]; B = [int]$a[5]; Name = $a[6] } }) }
function MeasureSt([IntPtr]$h, [string]$txt) {
    $L = Lay $h; $wr = [Drv]::WinRectOf($h)
    $by = @{}; foreach ($e in $L) { if ($e.Id -and -not $by.ContainsKey($e.Id)) { $by[$e.Id] = $e } }
    $s = $by['StatusText']; $ex = $by['ExcludedBox']; $et = $by['ExcludedTitle']
    if (-not $s -or -not $wr) { return $null }
    $ov = @($L | Where-Object { $_.Id -ne 'StatusText' -and $_.L -lt $s.R - 1 -and $s.L -lt $_.R - 1 -and $_.T -lt $s.B - 1 -and $s.T -lt $_.B - 1 -and -not ($_.L -le $s.L -and $_.R -ge $s.R -and $_.T -le $s.T -and $_.B -ge $s.B) } | ForEach-Object { if ($_.Id) { $_.Id } else { "'$($_.Name)'" } })
    [Drv]::ParkCorner(); [Drv]::Wait(200)
    $ik = [Drv]::InkInfo($wr[0] + 2, $s.T - 1, $wr[2] - $wr[0] - 4, $s.B - $s.T + 2) -split '\|'
    $ink = [pscustomobject]@{ L = [int]$ik[0]; T = [int]$ik[1]; R = [int]$ik[2]; B = [int]$ik[3]; Lines = [int]$ik[4]; Sum = [int]$ik[5] }
    $f = [Drv]::FontOf($h, 'StatusText') -split '\|'
    $mw = $(if ($f.Count -ge 2 -and $f[0]) { [Drv]::MeasureW($txt, $f[0], [double]$f[1]) } else { -1 })
    $ratio = $(if ($mw -gt 0) { [math]::Round($ink.Sum / ($mw * [Drv]::Scale), 2) } else { -1 })
    $clip = ($ink.R -ge $s.R - 1 -and $ink.Lines -eq 1) -or ($ink.R -ge $wr[2] - 6) -or ($ink.B -gt $wr[3] - 2) -or ($ratio -gt 0 -and $ratio -lt 0.85)
    $below = $ex -and $s.T -ge $ex.B
    return [pscustomobject]@{ S = $s; Ex = $ex; Et = $et; Win = $wr; Ov = $ov; Below = $below; Ink = $ink; Font = ($f -join ' '); Mw = $mw; Ratio = $ratio; Clip = $clip; InWin = ($s.L -ge $wr[0] -and $s.R -le $wr[2] -and $s.B -le $wr[3]) }
}
$script:openLog = @(); $script:openOk = 0; $script:openStage = '시작 전' 
function Open2 {
    $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { return $h }
    $pops = @([Drv]::PopupArr($pid0, $hwnd) | ForEach-Object { [Drv]::Info($_) })
    [void][Drv]::Fg($hwnd); [Drv]::Wait(200)
    $fgT = [Drv]::FgTitle(); $foc = [Drv]::FocusInfo()
    $h = [Drv]::OpenSettings($pid0, $hwnd, 3000)
    if ($h -ne [IntPtr]::Zero) { $script:openOk++; return $h }
    $script:openLog += ("[{0}] Ctrl+, 로 안 열림 (맨 앞 창 '{1}' · 키보드 초점 '{2}' · 떠 있던 창 {3}) → " -f $script:openStage, $fgT, $foc, $(if ($pops.Count) { $pops -join ' / ' } else { '없음' }))
    for ($i = 0; $i -lt 3; $i++) { [Drv]::Press(0x1B, $false); [Drv]::Wait(150) }
    [void][Drv]::Fg($hwnd); [Drv]::Wait(300)
    $h = [Drv]::OpenSettings($pid0, $hwnd, 3000)
    if ($h -ne [IntPtr]::Zero) { $script:openLog[-1] += "Esc 뒤 Ctrl+, 로 열림"; return $h }
    try { $r = [Drv]::SearchEl.Current.BoundingRectangle; [Drv]::LeftAt([int]($r.Left + $r.Width / 2), [int]($r.Top + $r.Height / 2)); [Drv]::Wait(300) } catch { }
    $foc2 = [Drv]::FocusInfo()
    $h = [Drv]::OpenSettings($pid0, $hwnd, 3000)
    if ($h -ne [IntPtr]::Zero) { $script:openLog[-1] += "검색창을 클릭해 초점 '$foc2' 을 준 뒤 Ctrl+, 로 열림"; return $h }
    $script:openLog[-1] += "검색창 클릭 뒤에도 안 됨 (초점 '$foc2') · "
    if ([Drv]::MenuIdx($pid0, $hwnd, 0)) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000) { $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { [Drv]::Wait(400); $script:openLog[-1] += "Ctrl+, 는 계속 안 됨 · 메뉴 → 설정 으로 열림"; return $h }; [Drv]::Wait(100) } }
    $script:openLog[-1] += "메뉴로도 안 열림"
    return [IntPtr]::Zero
}
function SetT([string]$id, [bool]$on) { $h = Open2; if ($h -eq [IntPtr]::Zero) { return $null }; $was = [Drv]::GetCheck($h, $id); if (-not [Drv]::SetCheck($h, $id, $on)) { Cancel $h; return $null }; $sw = Ok $h; return [pscustomobject]@{ Was = $was; Sw = $sw } }

$script:tool2 = 0
$tdir = Join-Path $env:TEMP 'hdrlang_test'
$pfile = 'C:\ProgramData\hdrlang_p.txt'
$lfile = Join-Path $tdir 'hdrlanglock.txt'
$hg = '[가-힣]'

function TX([string[]]$raw) { return @($raw | ForEach-Object { $a = $_ -split "`t", 7; [pscustomobject]@{ Type = $a[0]; Id = $a[1]; L = [int]$a[2]; T = [int]$a[3]; R = [int]$a[4]; B = [int]$a[5]; Name = $a[6] } }) }
function HasHg($x) { return [bool](@($x) | Where-Object { $_ -match $hg }) }
function Rows2 { return @(@([Drv]::VisNames() -split "`n") | Where-Object { $_.Trim() }) }
function Search2([string]$q, [int]$want) {
    [void][Drv]::Fg($hwnd)
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 15000) { [Drv]::Wait(150); $r = @(Rows2 | Where-Object { $_ -match [regex]::Escape($q) }); if ($r.Count -ge $want) { [Drv]::Wait(500); [Drv]::Init($hwnd); [void](CloseHist); return $true } }
    return $false
}
function FootAfter([scriptblock]$act) {
    $prev = [Drv]::FooterText(); & $act
    $sw = [Diagnostics.Stopwatch]::StartNew(); $t = $prev
    while ($sw.ElapsedMilliseconds -lt 2500) { $t = [Drv]::FooterText(); if ($t -ne $prev) { break }; [Drv]::Wait(40) }
    return $t
}
function ClipText { try { return (Get-Clipboard -Raw -ErrorAction Stop) } catch { return $null } }
function OpenWin([int]$idx) {
    $before = [Drv]::PopupArr($pid0, $hwnd)
    if (-not [Drv]::MenuIdx($pid0, $hwnd, $idx)) { return [IntPtr]::Zero }
    $h = [IntPtr]::Zero; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000 -and $h -eq [IntPtr]::Zero) { $h = [Drv]::NewPopup($pid0, $hwnd, $before); [Drv]::Wait(100) }
    if ($h -ne [IntPtr]::Zero) { [Drv]::Wait(700) }
    return $h
}
function CloseW([IntPtr]$h) { [Drv]::CloseWin($h); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 2000 -and [Drv]::Vis($h)) { [Drv]::Wait(100) }; [void][Drv]::Fg($hwnd) }
function HelpParse([IntPtr]$h) {
    $t = @(TX ([Drv]::AllTexts($h)) | Where-Object { $_.Type -eq 'Text' -and $_.Name -ne '✕' -and $_.Name.Trim() })
    $rows = @(); foreach ($e in ($t | Sort-Object T, L)) { $g = $rows | Where-Object { [math]::Abs($_.T - $e.T) -le 4 } | Select-Object -First 1; if (-not $g) { $g = [pscustomobject]@{ T = $e.T; E = @() }; $rows += $g }; $g.E += $e }
    foreach ($g in $rows) { $g.E = @($g.E | Sort-Object L) }
    $lastT = -1; for ($i = 0; $i -lt $rows.Count; $i++) { if ($rows[$i].E.Count -ge 2) { $lastT = $i } }
    $secs = @(); $notes = @(); $cur = $null; $tableTexts = @(); $first = $true
    for ($i = 0; $i -lt $rows.Count; $i++) {
        $g = $rows[$i]
        if ($g.E.Count -ge 2) {
            if (-not $cur) { $cur = [pscustomobject]@{ Head = ''; Rows = @() }; $secs += $cur }
            $l = $g.E[0].Name; $rr = (@($g.E | Select-Object -Skip 1 | ForEach-Object { $_.Name }) -join ' ')
            $cur.Rows += [pscustomobject]@{ L = $l; R = $rr }; $tableTexts += $l, $rr
        }
        elseif ($i -gt $lastT -and $lastT -ge 0) { $notes += $g.E[0].Name }
        elseif ($first) { $first = $false }
        else { $cur = [pscustomobject]@{ Head = $g.E[0].Name; Rows = @() }; $secs += $cur }
    }
    $secs = @($secs | Where-Object { $_.Rows.Count -gt 0 })
    $wr = [Drv]::WinRectOf($h)
    $ov = 0; for ($i = 0; $i -lt $t.Count; $i++) { for ($k = $i + 1; $k -lt $t.Count; $k++) { $a = $t[$i]; $b = $t[$k]; if ($a.L -lt $b.R - 2 -and $b.L -lt $a.R - 2 -and $a.T -lt $b.B - 2 -and $b.T -lt $a.B - 2) { $ov++ } } }
    $out = @($t | Where-Object { $_.L -lt $wr[0] -or $_.R -gt $wr[2] -or $_.B -gt $wr[3] }).Count
    $raw = @($t | Sort-Object T, L | ForEach-Object { "$($_.L),$($_.T)~$($_.R),$($_.B) '$($_.Name)'" })
    return [pscustomobject]@{ Secs = $secs; Notes = $notes; Table = $tableTexts; Ov = $ov; Out = $out; All = @($t | ForEach-Object { $_.Name }); Raw = $raw }
}
function Sig($p, $koLeft) { return (@($p.Secs | ForEach-Object { (@($_.Rows | ForEach-Object { $x = $_.L; if ($x -like 'folder:*') { 'folder:' } elseif ($koLeft -contains $x) { $x } } | Where-Object { $_ }) -join ',') }) -join ' | ') }
function NewPop($before, [int]$ms) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt $ms) { foreach ($x in [Drv]::PopupArr($pid0, $hwnd)) { if ($before -notcontains $x -and [Drv]::Vis($x)) { [Drv]::Wait(400); return $x } }; [Drv]::Wait(100) }; return [IntPtr]::Zero }
function DelAsk([string]$q) {
    if (-not (Search2 $q 1)) { return $null }
    [Drv]::ClickSlot(0, $false); [Drv]::Wait(300)
    $before = [Drv]::PopupArr($pid0, $hwnd); [Drv]::Press(0x2E, $false)
    $d = NewPop $before 3000
    return $d
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 8~10분). 7개 언어를 차례로 바꾸며 검색 도움말 · 하단 문구 · 툴팁 · 우클릭 · 설정 · 삭제 확인창 · 삭제 실패 창을 확인한다"
">>> 시험 파일을 만든다: $tdir (복사용 3개 · 잠근 파일 1개) · $pfile (보호 경로 경고용). 삭제 확인창은 Esc 로 닫고, 잠근 시험 파일만 [확인] 을 눌러 삭제 실패 창을 띄운다"
">>> 경로/이름 복사로 클립보드를 쓴다 (시작할 때의 글자 클립보드는 끝에 되돌림). 언어 유지 · 기본 언어 확인을 위해 앱을 두 번 재시작한다"
">>> 끝나면 앱을 종료 → 설정 파일을 처음 것으로 되돌림 → 다시 실행 · 시험 파일 지움"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd); [Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if (@(StrayDlgs).Count -gt 0 -or [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { "앱에 대화 상자 · 설정 창이 떠 있음 → 닫고 다시 실행"; return }
$j0 = J; if (-not $j0) { "설정 파일을 읽지 못함 → 시작하지 않음"; return }
Copy-Item -LiteralPath $cfg -Destination $bak -Force
$clip0 = ClipText
New-Item -ItemType Directory -Force -Path $tdir | Out-Null
1..3 | ForEach-Object { Set-Content -LiteralPath (Join-Path $tdir "hdrlangcopy$_.txt") -Value "hdrlang $_" -Encoding ASCII }
Set-Content -LiteralPath $lfile -Value 'lock' -Encoding ASCII
Set-Content -LiteralPath $pfile -Value 'protected test' -Encoding ASCII
$lockFs = [IO.File]::Open($lfile, 'Open', 'ReadWrite', 'None')
"처음: 검색 기록 $(@($j0.SearchHistory | Where-Object { $_ }).Count)개 / 언어 $($j0.Language) / 클립보드 글자 $(if ($null -ne $clip0) { "$($clip0.Length)자 (끝에 되돌림)" } else { '없음' }) / 시험 파일 만듦 / 설정 백업 '$bak'"
$top = @([Drv]::MenuTop($pid0, $hwnd)); $iLang = [array]::IndexOf($top, '언어'); $iHelp = [array]::IndexOf($top, '검색 도움말')
$langs = @(); if ($iLang -ge 0) { $langs = @([Drv]::LangRows($pid0, $hwnd, $iLang)) }
$kKo = [array]::IndexOf($langs, '한국어'); $kEn = [array]::IndexOf($langs, '영어'); $kJa = [array]::IndexOf($langs, '일본어')
if ($iLang -lt 0 -or $iHelp -lt 0 -or $langs.Count -ne 7 -or $kKo -lt 0 -or $kEn -lt 0) { Tool "메뉴에서 언어 · 검색 도움말을 찾지 못함" }
if ((Go) -and -not (Search2 'hdrlangcopy' 3)) { Tool "시험 파일 3개가 검색되지 않음 (인덱스 반영 대기 15초)" }

$okIdx = -1
$needHelp = [bool]((1..7) | Where-Object { Want $_ }); $needCopy = [bool]((8..12) | Where-Object { Want $_ }); $needNote = [bool]((13..15) | Where-Object { Want $_ }); $needRest = [bool]((16..28) | Where-Object { Want $_ })
$Res = @{}
if (Go) {
    for ($i = 0; $i -lt 7; $i++) {
        if (-not [Drv]::LangPick($pid0, $hwnd, $iLang, $i)) { Tool "$($langs[$i]) 로 바꾸지 못함"; break }
        [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd)
        $k = (JKey 'Language').Value
        ""
        "== $($langs[$i]) (설정 '$k')"
        $o = [pscustomobject]@{ Lang = $langs[$i]; Key = $k; Help = $null; Foot = @{}; Clip = @{}; Tips = @{}; MaxN = ''; MaxM = ''; Hist = @(); Ctx = @(); Set = @(); HotT = ''; Ask = ''; AskBtn = @(); AskGone = $false; Fail = ''; FailWin = '' }
        if ($needHelp) { $wH = OpenWin $iHelp; if ($wH -ne [IntPtr]::Zero) { $o.Help = HelpParse $wH; CloseW $wH } }
        if ($needRest) {
        [void][Drv]::SetText(''); [Drv]::Wait(300); [Drv]::ClickId('SearchBox'); [Drv]::Wait(800); $o.Hist = @([Drv]::HistoryTips($pid0, $hwnd)); [void](CloseHist)
        foreach ($t in [Drv]::ButtonTips($hwnd)) { $a = $t -split "`t", 2; if ($a[0]) { $o.Tips[$a[0]] = $a[1] } }
        $o.MaxN = [Drv]::HelpOf($hwnd, 'MaximizeButton')
        if ([Drv]::InvokeIn($hwnd, 'MaximizeButton')) { [Drv]::Wait(800); $o.MaxM = [Drv]::HelpOf($hwnd, 'MaximizeButton'); [void][Drv]::InvokeIn($hwnd, 'MaximizeButton'); [Drv]::Wait(800); [Drv]::Init($hwnd) }
        $sh = Open2; if ($sh -ne [IntPtr]::Zero) { $o.Set = @(TX ([Drv]::AllTexts($sh)) | ForEach-Object { $_.Name }); $o.HotT = [Drv]::TextOfId($sh, 'HotkeyTitle'); Cancel $sh }
        }
        if (($needCopy -or $needRest) -and (Search2 'hdrlangcopy' 3)) {
            if ($needRest) { $o.Ctx = @([Drv]::ContextNames($pid0, $hwnd, 0)); [void][Drv]::Fg($hwnd) }
            foreach ($c in @(@('Path', 'CtxCopyPath', 1), @('Name', 'CtxCopyName', 1), @('Paths', 'CtxCopyPath', 3), @('Names', 'CtxCopyName', 3))) {
                [Drv]::ClickSlot(0, $false); if ($c[2] -eq 3) { [Drv]::ClickSlot(1, $true); [Drv]::ClickSlot(2, $true) }; [Drv]::Wait(300)
                Set-Clipboard -Value 'hdrlang-empty'
                $o.Foot[$c[0]] = FootAfter { [void][Drv]::CtxClick($pid0, $hwnd, 0, $c[1]) }
                [Drv]::Wait(200); $o.Clip[$c[0]] = ClipText
            }
            [Drv]::ClickSlot(0, $false)
        }
        $d = $(if ($needRest) { DelAsk 'hdrlang_p.txt' } else { [IntPtr]::Zero })
        if ($d -ne [IntPtr]::Zero) {
            $o.Ask = [Drv]::DlgText($d); $o.AskBtn = @([Drv]::DlgButtons($d) | ForEach-Object { ($_ -split "`t")[0] })
            if ($k -eq 'ko') { $okIdx = [array]::IndexOf($o.AskBtn, '확인') }
            [void][Drv]::Fg($d); [Drv]::Press(0x1B, $false); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 2000 -and [Drv]::Vis($d)) { [Drv]::Wait(100) }
            $o.AskGone = -not [Drv]::Vis($d) -and (Test-Path -LiteralPath $pfile)
            if (-not $o.AskGone -and [Drv]::Vis($d)) { [Drv]::CloseWin($d); [Drv]::Wait(500) }
        }
        $d = $(if ($needRest) { DelAsk 'hdrlanglock.txt' } else { [IntPtr]::Zero })
        if ($d -ne [IntPtr]::Zero -and $okIdx -ge 0) {
            $before = @([Drv]::PopupArr($pid0, $hwnd)) + @($d); $op0 = @([Drv]::OpWindows())
            [void][Drv]::DlgPress($d, $okIdx)
            $sw = [Diagnostics.Stopwatch]::StartNew(); $fw = [IntPtr]::Zero
            while ($sw.ElapsedMilliseconds -lt 10000 -and $fw -eq [IntPtr]::Zero) {
                foreach ($x in [Drv]::OpWindows()) { if ($op0 -notcontains $x) { $o.FailWin += "Windows 창 '$([Drv]::Info($x))' 닫음 · "; [Drv]::CloseWin($x); $op0 += $x } }
                foreach ($x in [Drv]::PopupArr($pid0, $hwnd)) { if ($before -notcontains $x -and [Drv]::Vis($x)) { $fw = $x } }
                [Drv]::Wait(150)
            }
            if ($fw -ne [IntPtr]::Zero) { [Drv]::Wait(500); $o.Fail = (@(TX ([Drv]::AllTexts($fw)) | ForEach-Object { $_.Name }) -join ' | '); CloseW $fw } else { $o.Fail = '' }
            $o.FailWin += "잠근 파일 남음 $(Test-Path -LiteralPath $lfile)"
        }
        elseif ($d -ne [IntPtr]::Zero) { [void][Drv]::Fg($d); [Drv]::Press(0x1B, $false); [Drv]::Wait(500) }
        $Res[$k] = $o
        Write-Host ("  도움말 절 {0}개: {1} · 아래 안내 {2}줄" -f $(if ($o.Help) { $o.Help.Secs.Count } else { '-' }), $(if ($o.Help) { (@($o.Help.Secs | ForEach-Object { "$($_.Head)($($_.Rows.Count))" }) -join ' → ') } else { '창 못 엶' }), $(if ($o.Help) { $o.Help.Notes.Count } else { '-' }))
        Write-Host ("  하단: 경로 '{0}' / 이름 '{1}' / 경로 3개 '{2}' / 이름 3개 '{3}'" -f $o.Foot['Path'], $o.Foot['Name'], $o.Foot['Paths'], $o.Foot['Names'])
        Write-Host ("  툴팁: {0} · 최대화 '{1}' → 최대화된 뒤 '{2}' · 기록 줄 단추 '{3}'" -f (@($o.Tips.Keys | Sort-Object | ForEach-Object { "$_='$($o.Tips[$_])'" }) -join ' '), $o.MaxN, $o.MaxM, ($o.Hist -join "' / '"))
        Write-Host ("  삭제 확인창 '{0}' 단추 [{1}] · Esc 로 닫힘·파일 남음 {2}" -f $o.Ask, ($o.AskBtn -join ', '), $o.AskGone)
        Write-Host ("  삭제 실패 창 '{0}' · {1}" -f $o.Fail, $o.FailWin)
    }
}

$Nt = $null
if ((Go) -and $Res.Count -eq 7 -and ($needNote -or $needCopy -or $needRest)) {
    ""
    "[알림 · 선택 요약이 언어를 따라 바뀌는지 (v1.3.6)]"
    [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kKo); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd)
    $Nt = [pscustomobject]@{ N0 = ''; N1 = ''; S0 = ''; S1 = ''; U1 = '' }
    if (Search2 'hdrlangcopy' 3) {
        [Drv]::ClickSlot(0, $false); [Drv]::Wait(300)
        $Nt.N0 = FootAfter { [void][Drv]::CtxClick($pid0, $hwnd, 0, 'CtxCopyPath') }
        $sw = [Diagnostics.Stopwatch]::StartNew(); [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kEn); [Drv]::Wait(1200); [void][Drv]::Fg($hwnd)
        $Nt.N1 = [Drv]::FooterText(); $ntMs = $sw.ElapsedMilliseconds
        Write-Host ("  한국어 알림 '{0}' → {1} ms 뒤 영어로 바꿈 → 하단 '{2}'" -f $Nt.N0, $ntMs, $Nt.N1)
        [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kKo); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd)
        [void](Search2 'hdrlangcopy' 3); [Drv]::Wait(9000)
        [Drv]::ClickSlot(0, $false); [Drv]::ClickSlot(1, $true); [Drv]::ClickSlot(2, $true); [Drv]::Wait(800); $Nt.S0 = [Drv]::FooterText()
        [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kEn); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd); $Nt.S1 = [Drv]::FooterText()
        [Drv]::ClickSlot(0, $true); [Drv]::ClickSlot(1, $true); [Drv]::ClickSlot(2, $true); [Drv]::Wait(800); $Nt.U1 = [Drv]::FooterText()
        Write-Host ("  3개 선택(한국어) '{0}' → 영어로 바꿈 '{1}' → 선택 풂 '{2}'" -f $Nt.S0, $Nt.S1, $Nt.U1)
    }
    [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kKo); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd)
    $koBack = [pscustomobject]@{ Top = @([Drv]::MenuTop($pid0, $hwnd)); Set = @(); Ctx = @(); Foot = '' }
    $sh = Open2; if ($sh -ne [IntPtr]::Zero) { $koBack.Set = @(TX ([Drv]::AllTexts($sh)) | ForEach-Object { $_.Name }); Cancel $sh }
    if (Search2 'hdrlangcopy' 3) { $koBack.Ctx = @([Drv]::ContextNames($pid0, $hwnd, 0)); [void][Drv]::Fg($hwnd); [Drv]::ClickSlot(0, $false); [Drv]::Wait(300); $koBack.Foot = FootAfter { [void][Drv]::CtxClick($pid0, $hwnd, 0, 'CtxCopyPath') } }
}

if ((Go) -and $Res.Count -eq 7) {
    $ks = @('ko', 'en', 'zh', 'ja', 'es', 'de', 'fr') | Where-Object { $Res[$_] }
    $koP = $Res['ko'].Help; $koLeft = @($koP.Secs | ForEach-Object { $_.Rows } | ForEach-Object { $_.L })
    ""
    "=== 검색 도움말 (v1.3.1 · v1.3.5) ==="
    if ($needHelp) {
    if ($koP.Secs.Count -ne 5) { Write-Host "    한국어 도움말 글자 위치 (절 분석 확인용):"; $koP.Raw | ForEach-Object { Write-Host "      $_" } }
    "[1] 7개 언어 모두 섹션 순서가 같다 (기본 → 제외 → 특정 폴더 → 와일드카드 → 크기·날짜)"
    $cnt = { param($p) (@($p.Secs | ForEach-Object { $_.Rows.Count }) -join ',') }
    $koCnt = & $cnt $koP
    $heads = @($koP.Secs | ForEach-Object { $_.Head }); $hOk = $heads.Count -eq 5 -and $heads[0] -match '기본' -and $heads[1] -match '빼|제외' -and $heads[2] -match '폴더' -and $heads[3] -match '와일드카드' -and $heads[4] -match '크기|날짜'
    foreach ($k in $ks) { Write-Host ("    {0}: {1}" -f $k, (@($Res[$k].Help.Secs | ForEach-Object { "$($_.Head)[$(@($_.Rows | ForEach-Object { $_.L }) -join ' / ')]" }) -join ' → ')) }
    $b = @($ks | Where-Object { -not $Res[$_].Help -or $Res[$_].Help.Secs.Count -ne 5 -or (& $cnt $Res[$_].Help) -ne $koCnt })
    Mark ($hOk -and $b.Count -eq 0) ("한국어 절 순서 {0} · 절마다 예시 수 {1} · 7개 언어 모두 절 5개 · 예시 수가 한국어와 같음: 다른 언어 {2}" -f ($heads -join ' → '), $koCnt, $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[2] folder: 예시가 7개 언어 모두 와일드카드 절 끝에 있다 (크기·날짜 절이 아님)"
    $b = @($ks | Where-Object { $s = $Res[$_].Help.Secs; -not ($s.Count -eq 5 -and $s[3].Rows[-1].L -match 'folder:' -and -not ($s[4].Rows | Where-Object { $_.L -match 'folder:' })) })
    Mark ($b.Count -eq 0) ("와일드카드 절 마지막 예시에 folder: 가 있고 크기·날짜 절에는 folder: 없음: 어긋난 언어 {0}" -f $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[3] 와일드카드 예시가 7개 언어 모두 5개 (IMG_*_….txt → IMG_*_…* → …*… → …?.jpg → … folder:)"
    $b = @(); foreach ($k in $ks) { $r = @($Res[$k].Help.Secs[3].Rows | ForEach-Object { $_.L }); if (-not ($r.Count -eq 5 -and $r[0] -match '^IMG_\*_[^*?]+\.txt$' -and $r[1] -match '^IMG_\*_[^*?.]+\*$' -and $r[2] -match '\*' -and $r[2] -notmatch '^IMG_' -and $r[3] -match '\?\.jpg$' -and $r[4] -match 'folder:')) { $b += "$k [$($r -join ' / ')]" } }
    Mark ($b.Count -eq 0) ("모양 순서가 어긋난 언어 {0}" -f $(if ($b.Count) { $b -join ' / ' } else { '없음' }))
    "[4] '* 이 있으면 이름 전체가…' 설명이 표 안이 아니라 맨 아래 안내 문단에 있다"
    $inNote = @($koP.Notes | Where-Object { $_ -match '이름 전체' }); $inTab = @($koP.Table | Where-Object { $_ -match '이름 전체' })
    Mark ($inNote.Count -ge 1 -and $inTab.Count -eq 0) ("한국어: 아래 안내 문단에 있음 {0}개 · 표 안에 있음 {1}개 · 안내 '{2}'" -f $inNote.Count, $inTab.Count, ($inNote -join ' / '))
    "[5] 그 설명이 7개 언어 모두 나온다 (아래 안내 문단 수가 한국어와 같음)"
    $b = @($ks | Where-Object { $Res[$_].Help.Notes.Count -ne $koP.Notes.Count -or -not ($Res[$_].Help.Notes -join '') }); $ks | ForEach-Object { Write-Host ("    {0}: {1}" -f $_, ($Res[$_].Help.Notes -join ' / ')) }
    Mark ($b.Count -eq 0) ("아래 안내 문단 {0}줄이 7개 언어 모두 있음: 어긋난 언어 {1}" -f $koP.Notes.Count, $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[6] 크기·날짜 절 맨 아래에 '>100MB >week' 예시 (7개 언어)"
    $b = @($ks | Where-Object { $s = $Res[$_].Help.Secs; -not ($s.Count -eq 5 -and $s[4].Rows[-1].L -eq '>100MB >week' -and $s[4].Rows[-1].R) })
    Mark ($b.Count -eq 0) ("한국어 '{0}' — '{1}' · 어긋난 언어 {2}" -f $koP.Secs[4].Rows[-1].L, $koP.Secs[4].Rows[-1].R, $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[7] 7개 언어 모두 두 열 정렬이 흐트러지지 않는다 (겹침 · 창 밖 0)"
    $b = @($ks | Where-Object { $Res[$_].Help.Ov -gt 0 -or $Res[$_].Help.Out -gt 0 })
    Mark ($b.Count -eq 0) ("겹치거나 창 밖으로 나간 글자가 있는 언어 {0}" -f $(if ($b.Count) { ($b | ForEach-Object { "$_(겹침 $($Res[$_].Help.Ov) · 창 밖 $($Res[$_].Help.Out))" }) -join ',' } else { '없음' }))

    }
    if ($needCopy) {
    ""
    "=== 하단 문구 지역화 (v1.3.5) ==="
    $e = $Res['en']
    "[8] 영어: 하나 우클릭 → 경로 복사 → 'Path copied: …'"
    Mark ($e.Foot['Path'] -match '^Path copied: .*hdrlangcopy' -and $e.Clip['Path'] -match 'hdrlangcopy') ("하단 '{0}' · 클립보드 '{1}'" -f $e.Foot['Path'], $e.Clip['Path'])
    "[9] 영어: 하나 우클릭 → 이름 복사 → 'Name copied: …'"
    Mark ($e.Foot['Name'] -match '^Name copied: .*hdrlangcopy' -and $e.Clip['Name'] -match '^hdrlangcopy') ("하단 '{0}' · 클립보드 '{1}'" -f $e.Foot['Name'], $e.Clip['Name'])
    "[10] 영어: 3개 선택 → 'N paths copied' / 'N names copied'"
    $n1 = @(($e.Clip['Paths'] -split "`r?`n") | Where-Object { $_ }).Count; $n2 = @(($e.Clip['Names'] -split "`r?`n") | Where-Object { $_ }).Count
    Mark ($e.Foot['Paths'] -match '^3 paths copied' -and $e.Foot['Names'] -match '^3 names copied' -and $n1 -eq 3 -and $n2 -eq 3) ("하단 '{0}' / '{1}' · 클립보드 줄 {2} / {3}" -f $e.Foot['Paths'], $e.Foot['Names'], $n1, $n2)
    "[11] 7개 언어 모두 해당 언어로 나온다"
    $b = @(); foreach ($k in $ks) { $f = $Res[$k].Foot; $v = @('Path', 'Name', 'Paths', 'Names' | ForEach-Object { $f[$_] }); Write-Host ("    {0}: {1}" -f $k, ($v -join ' | ')); if (@($v | Where-Object { -not $_ }).Count -or @($v | Select-Object -Unique).Count -ne 4 -or ($k -ne 'ko' -and (HasHg $v)) -or ($k -eq 'ko' -and @($v | Where-Object { $_ -match $hg }).Count -ne 4) -or $f['Paths'] -notmatch '3' -or $f['Names'] -notmatch '3') { $b += $k } }
    Mark ($b.Count -eq 0) ("네 문구가 모두 있고 서로 다르며, 한국어는 한글 · 다른 언어는 한글 없음 · 3개 문구에 3: 어긋난 언어 {0}" -f $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[12] 한국어로 되돌리면 기존 문구가 나온다"
    Mark ($koBack -and $koBack.Foot -and ($koBack.Foot -replace '\d', '') -eq ($Res['ko'].Foot['Path'] -replace '\d', '')) ("처음 한국어 '{0}' / 되돌린 뒤 '{1}'" -f $Res['ko'].Foot['Path'], $koBack.Foot)

    }
    if ($needNote) {
    ""
    "=== 언어를 바꾸면 하단 알림도 바뀐다 (v1.3.6) ==="
    "[13] 알림이 떠 있는 8초 안에 English 로 → 알림이 사라지고 영어 드라이브 합계"
    Mark ($Nt -and $Nt.N0 -match $hg -and $Nt.N1 -and -not ($Nt.N1 -match $hg) -and $Nt.N1 -notmatch 'copied' -and ($Nt.N1 -match 'C:' -or $Nt.N1 -match '^1 selected')) ("한국어 알림 '{0}' → 영어로 바꾼 뒤 '{1}' (복사하려고 1개를 선택해 둔 상태라 영어 선택 요약이 나오면 정상)" -f $Nt.N0, $Nt.N1)
    "[14] 선택한 채 언어를 바꾸면 새 언어의 선택 요약"
    Mark ($Nt -and $Nt.S0 -match $hg -and $Nt.S1 -and -not ($Nt.S1 -match $hg) -and $Nt.S1 -match '3' -and $Nt.S1 -notmatch 'C:.*\+') ("한국어 '{0}' → 영어 '{1}'" -f $Nt.S0, $Nt.S1)
    "[15] 그 뒤 선택을 풀면 드라이브 합계가 새 언어로 (옛 언어 문구가 되살아나지 않음)"
    Mark ($Nt -and $Nt.U1 -and -not ($Nt.U1 -match $hg) -and $Nt.U1 -ne $Nt.S1) ("선택 푼 뒤 '{0}'" -f $Nt.U1)

    }
    if ($needRest) {
    ""
    "=== 삭제 관련 문구 · 툴팁 (v1.3.1) ==="
    "[16] 최대화 버튼 툴팁이 7개 언어로 (최대화 / 복원)"
    $b = @($ks | Where-Object { $o = $Res[$_]; -not $o.MaxN -or -not $o.MaxM -or $o.MaxN -eq $o.MaxM -or ($_ -ne 'ko' -and (HasHg @($o.MaxN, $o.MaxM))) -or ($_ -eq 'ko' -and -not ($o.MaxN -match '최대화' -and $o.MaxM -match '복원')) })
    Mark ($b.Count -eq 0) ("{0} · 어긋난 언어 {1}" -f (@($ks | ForEach-Object { "$_ '$($Res[$_].MaxN)'/'$($Res[$_].MaxM)'" }) -join ' · '), $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[17] 중국어 · 일본어 글자가 깨지지 않는다 (대체 문자 · ? 없음 · 한자/가나 있음)"
    $b = @(); foreach ($k in 'zh', 'ja') { $all = @($Res[$k].Set + $Res[$k].Ctx + $Res[$k].Help.All + @($Res[$k].Tips.Values)); $bad = @($all | Where-Object { $_ -match '\uFFFD|\?\?' }); $cjk = @($all | Where-Object { $_ -match '[\u3040-\u30FF\u4E00-\u9FFF]' }).Count; if ($bad.Count -or $cjk -lt 10) { $b += "$k (깨짐 $($bad.Count) · 한자/가나 글자 $cjk)" } else { Write-Host ("    {0}: 글자 {1}개 중 한자/가나가 든 것 {2}개 · 대체 문자 0" -f $k, $all.Count, $cjk) } }
    Mark ($b.Count -eq 0) ("문자열 기준 깨짐 없음 (화면 글꼴 렌더링은 11장 lang_check 출력 · 그림으로 확인): 어긋난 것 {0}" -f $(if ($b.Count) { $b -join ' / ' } else { '없음' }))
    "[19] 타이틀바 버튼 툴팁 (메뉴 / 최소화 / 최대화 / 닫기)"
    $tb = @('MenuDropdownButton', 'MinimizeButton', 'MaximizeButton'); $b = @()
    foreach ($k in $ks) { $tp = $Res[$k].Tips; $cl = @($tp.Keys | Where-Object { $_ -match 'Close' -and $_ -ne 'ClearSearchButton' }); $miss = @($tb | Where-Object { -not $tp[$_] }); if ($miss.Count -or $cl.Count -eq 0 -or ($k -ne 'ko' -and (HasHg @($tb + $cl | ForEach-Object { $tp[$_] })))) { $b += "$k (없음 $($miss -join ',') · 닫기 $($cl -join ','))" } }
    Mark ($b.Count -eq 0) ("7개 언어 모두 메뉴 · 최소화 · 최대화 · 닫기 툴팁이 있고 그 언어: 어긋난 것 {0}" -f $(if ($b.Count) { $b -join ' / ' } else { '없음' }))
    "[20] 검색 버튼 툴팁 (검색 → Search)"
    Mark ($Res['ko'].Tips['SearchButton'] -match '검색' -and $Res['en'].Tips['SearchButton'] -match '^Search' -and -not (@($ks | Where-Object { $_ -ne 'ko' -and ($Res[$_].Tips['SearchButton'] -match $hg -or -not $Res[$_].Tips['SearchButton']) }).Count)) ((@($ks | ForEach-Object { "$_ '$($Res[$_].Tips['SearchButton'])'" }) -join ' · '))
    "[21] 기록 삭제 단추 툴팁 (삭제 → Delete)"
    Mark ($Res['ko'].Hist[-1] -match '삭제' -and $Res['en'].Hist[-1] -match 'Delete' -and -not (@($ks | Where-Object { $_ -ne 'ko' -and ($Res[$_].Hist[-1] -match $hg -or -not $Res[$_].Hist[-1]) }).Count)) ((@($ks | ForEach-Object { "$_ '$($Res[$_].Hist[-1])'" }) -join ' · '))
    "[22] 우클릭 메뉴 항목들"
    $b = @($ks | Where-Object { $c = $Res[$_].Ctx; $c.Count -lt 10 -or ($_ -ne 'ko' -and (HasHg $c)) -or ($_ -eq 'ko' -and -not (HasHg $c)) })
    Mark ($b.Count -eq 0) ("7개 언어 우클릭 항목 수 {0} · 그 언어가 아닌 것 {1}" -f (@($ks | ForEach-Object { "$_=$($Res[$_].Ctx.Count)" }) -join ' '), $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[23] 설정 창의 모든 텍스트 (토글 제목 / 설명 / 확인 단추)"
    $b = @($ks | Where-Object { $s = $Res[$_].Set; $s.Count -lt 15 -or ($_ -ne 'ko' -and (HasHg $s)) })
    Mark ($b.Count -eq 0) ("7개 언어 설정 글자 수 {0} · 한글이 남은 언어 {1}" -f (@($ks | ForEach-Object { "$_=$($Res[$_].Set.Count)" }) -join ' '), $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[24] 삭제 확인창의 ⚠ 경고 문구도 언어에 맞게 (보호 경로 시험 파일 · Esc 로 닫음)"
    $b = @($ks | Where-Object { $o = $Res[$_]; -not ($o.Ask -match '⚠') -or -not $o.AskGone -or ($_ -ne 'ko' -and (HasHg $o.Ask)) -or ($_ -eq 'ko' -and -not ($o.Ask -match $hg)) })
    Mark ($b.Count -eq 0) ("7개 언어 확인창에 ⚠ 경고 · 그 언어 · Esc 로 닫히고 파일 남음: 어긋난 언어 {0}" -f $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[25] 삭제 실패 진단 창이 7개 언어로 (잠근 시험 파일)"
    $b = @($ks | Where-Object { $o = $Res[$_]; -not $o.Fail -or ($_ -ne 'ko' -and (HasHg $o.Fail)) -or ($_ -eq 'ko' -and -not ($o.Fail -match $hg)) })
    Mark ($okIdx -ge 0 -and $b.Count -eq 0) ("7개 언어 삭제 실패 창이 그 언어로 나옴: 어긋난 언어 {0}" -f $(if ($b.Count) { $b -join ',' } else { '없음' }))
    "[26] 한국어 설정 창 단축키 항목이 '전역 단축키 (Win+Alt+S)'"
    Mark ($Res['ko'].HotT -eq '전역 단축키 (Win+Alt+S)') ("한국어 '{0}'" -f $Res['ko'].HotT)
    "[27] 다시 한국어로 → 전부 한국어로 복귀"
    Mark ($koBack -and (HasHg $koBack.Top) -and (HasHg $koBack.Set) -and (HasHg $koBack.Ctx) -and @($koBack.Top | Where-Object { $_ -notmatch $hg -and $_ -notmatch '^\(?CSV' }).Count -le 1) ("메뉴 '{0}' · 설정 한글 {1}개 · 우클릭 한글 {2}개" -f ($koBack.Top -join ' / '), @($koBack.Set | Where-Object { $_ -match $hg }).Count, @($koBack.Ctx | Where-Object { $_ -match $hg }).Count)
    }
}

if ((Go) -and $Res.Count -eq 7 -and $needRest) {
    ""
    "[18] 언어를 바꾼 뒤 재시작 → 그 언어가 유지된다 (일본어로 바꾸고 재시작)"
    [void][Drv]::LangPick($pid0, $hwnd, $iLang, $kJa); [Drv]::Wait(1500)
    if (ExitApp) { $null = LaunchWait; [void](WaitReady2 120); $t = @([Drv]::MenuTop($pid0, $hwnd)); $kk = (JKey 'Language').Value; Mark ($kk -eq 'ja' -and -not (HasHg $t) -and @($t | Where-Object { $_ -match '[\u3040-\u30FF\u4E00-\u9FFF]' }).Count -ge 5) ("재시작 뒤 설정 '{0}' · 메뉴 '{1}'" -f $kk, ($t -join ' / ')) } else { Tool "앱을 메뉴로 종료하지 못함" }
    ""
    "[28] 한국어 확인: 언어 설정이 없을 때 (처음 실행처럼) Windows 표시 언어를 따른다 → 한국어"
    if (ExitApp) {
        $raw = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json; $rk = @($raw.PSObject.Properties | Where-Object { $_.Name -eq 'Language' }); if ($rk) { $raw.PSObject.Properties.Remove('Language') }
        [IO.File]::WriteAllText($cfg, ($raw | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
        $null = LaunchWait; [void](WaitReady2 120); $t = @([Drv]::MenuTop($pid0, $hwnd))
        Mark ((HasHg $t) -and @($t | Where-Object { $_ -match $hg }).Count -ge 9) ("Windows 표시 언어 '{0}' · 설정의 Language 지우고 실행 → 메뉴 '{1}'" -f (Get-UICulture).Name, ($t -join ' / '))
    }
    else { Tool "앱을 메뉴로 종료하지 못함" }
    Write-Host "    [29] 나머지 언어(그 외는 영어) 경로는 이 PC 의 표시 언어가 한국어라 측정하지 않음 (체크리스트에 '환경상 미확인' 으로 적힌 항목)"
}

""
"[정리] 앱 종료 → 설정 파일 되돌림 → 다시 실행 · 시험 파일 지움 · 클립보드 되돌림"
try { $lockFs.Close() } catch { }
$sh = [Drv]::FindSettings($pid0, $hwnd); if ($sh -ne [IntPtr]::Zero) { Cancel $sh }
$restored = $false
if (ExitApp) { Copy-Item -LiteralPath $bak -Destination $cfg -Force; $restored = $true; $null = LaunchWait; [void](WaitReady2 120) }
else { "  앱을 종료하지 못해 설정 파일을 되돌리지 못함 → 앱을 끈 뒤 '$bak' 를 '$cfg' 로 복사하세요" }
Remove-Item -LiteralPath $tdir -Recurse -Force -ErrorAction SilentlyContinue; Remove-Item -LiteralPath $pfile -Force -ErrorAction SilentlyContinue
$bin = 0; try { $sh2 = New-Object -ComObject Shell.Application; foreach ($it in @($sh2.Namespace(10).Items())) { if ($it.Name -match '^hdrlang') { $bin++ } } } catch { }
if ($null -ne $clip0) { Set-Clipboard -Value $clip0 } else { Set-Clipboard -Value $null -ErrorAction SilentlyContinue }
$j9 = J
$same9 = $j9 -and (($j9 | ConvertTo-Json -Depth 10 -Compress) -eq ((Get-Content -LiteralPath $bak -Raw -Encoding UTF8 | ConvertFrom-Json) | ConvertTo-Json -Depth 10 -Compress))
Mark ($restored -and $same9 -and -not (Test-Path -LiteralPath $tdir) -and -not (Test-Path -LiteralPath $pfile)) ("설정 파일 되돌림 {0} · 처음과 같음 {1} / 검색 기록 {2}개 · 언어 {3} / 시험 파일 남음 {4} · 휴지통의 시험 파일 {5}개" -f $restored, $same9, @($j9.SearchHistory | Where-Object { $_ }).Count, $j9.Language, ((Test-Path -LiteralPath $tdir) -or (Test-Path -LiteralPath $pfile)), $bin)
if ($restored -and $same9) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }
""
if ($script:tool + $script:tool2 -gt 0) { "판정 보류: 스크립트 문제 $($script:tool + $script:tool2)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 11장 추가 항목(검색 도움말 · 하단 문구 · 알림 · 삭제 관련 문구)이 모두 기대대로 동작한다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
