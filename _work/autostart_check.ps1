param([string]$Only, [switch]$Reset)
$p = $null; $hwnd = [IntPtr]::Zero; $pid0 = 0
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

    class NoteForm : Form
    {
        protected override bool ShowWithoutActivation { get { return true; } }
        protected override CreateParams CreateParams { get { var p = base.CreateParams; p.ExStyle |= 0x08000008; return p; } }
    }
    static NoteForm note;
    static Label noteText;

    public static void Note(string text, bool alert)
    {
        if (note == null)
        {
            note = new NoteForm();
            note.FormBorderStyle = FormBorderStyle.None;
            note.StartPosition = FormStartPosition.Manual;
            note.TopMost = true;
            note.ShowInTaskbar = false;
            note.Size = new Size(460, 90);
            var wa = Screen.PrimaryScreen.WorkingArea;
            note.Location = new Point(wa.Right - 480, wa.Top + 20);
            noteText = new Label();
            noteText.Dock = DockStyle.Fill;
            noteText.Font = new Font("Malgun Gothic", 13, FontStyle.Bold);
            noteText.TextAlign = ContentAlignment.MiddleCenter;
            note.Controls.Add(noteText);
            note.Show();
        }
        note.BackColor = alert ? Color.FromArgb(200, 40, 40) : Color.FromArgb(50, 50, 55);
        noteText.ForeColor = Color.White;
        noteText.Text = text;
        note.Refresh();
        Application.DoEvents();
    }

    public static void NoteClose()
    {
        if (note != null) { note.Close(); note.Dispose(); note = null; }
        Application.DoEvents();
    }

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

$task = 'HdrTracer AutoStart'
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$bak = Join-Path $env:TEMP 'hdr_autostart_settings_backup.json'
$stf = Join-Path $env:TEMP 'hdr_autostart_state.json'
$shots = Join-Path $env:TEMP 'hdr_autostart_shots'
$exe = 'D:\My App\HdrTracer\HdrTracer.exe'
$script:tool2 = 0

function Save { $state | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $stf -Encoding UTF8 }
function Rec([string]$k, [bool]$ok, [string]$msg) { Mark $ok "[$k] $msg"; $state.Results = @(@($state.Results | Where-Object { -not ($_.K -eq $k -and $_.Phase -eq $state.Phase) }) + [pscustomobject]@{ K = $k; Ok = $ok; Msg = $msg; Phase = $state.Phase }); Save }
function AttachWait([int]$ms) { $sw = [Diagnostics.Stopwatch]::StartNew(); do { if (Attach) { return $true }; [Drv]::Wait(250) } while ($sw.ElapsedMilliseconds -lt $ms); return $false }
function Info([string]$msg) { Write-Host "    $msg" }
function TaskObj { return (Get-ScheduledTask -TaskName $task -ErrorAction SilentlyContinue) }
function TaskXml { try { return [xml](Export-ScheduledTask -TaskName $task -ErrorAction Stop) } catch { return $null } }
function TaskDesc {
    $x = TaskXml; if (-not $x) { return $null }
    $ns = New-Object Xml.XmlNamespaceManager($x.NameTable); $ns.AddNamespace('t', 'http://schemas.microsoft.com/windows/2004/02/mit/task')
    $rl = $x.SelectSingleNode('//t:Principals/t:Principal/t:RunLevel', $ns)
    $lt = @($x.SelectNodes('//t:Triggers/t:LogonTrigger', $ns)).Count
    $ot = @($x.SelectNodes('//t:Triggers/*', $ns) | ForEach-Object { $_.LocalName })
    $cmd = $x.SelectSingleNode('//t:Actions/t:Exec/t:Command', $ns)
    $arg = $x.SelectSingleNode('//t:Actions/t:Exec/t:Arguments', $ns)
    $uid = $x.SelectSingleNode('//t:Triggers/t:LogonTrigger/t:UserId', $ns)
    return [pscustomobject]@{ RunLevel = $(if ($rl) { $rl.InnerText } else { '(없음 = 제한된 권한)' }); Logon = $lt; Triggers = ($ot -join ','); Cmd = $(if ($cmd) { $cmd.InnerText.Trim('"') } else { '' }); Args = $(if ($arg) { $arg.InnerText } else { '' }); User = $(if ($uid) { $uid.InnerText } else { '(모든 사용자)' }) }
}
function Visible([int]$id) { return @([Drv]::WinsOfPid($id) | Where-Object { [Drv]::Vis($_) -and [Drv]::Title($_) -match 'HdrTracer' }) }
function MainOf([int]$id) { $w = Visible $id; if ($w.Count) { return $w[0] } else { return [IntPtr]::Zero } }
function Attach {
    $x = Procs | Select-Object -First 1; if (-not $x) { return $false }
    $h = MainOf $x.Id; if ($h -eq [IntPtr]::Zero) { return $false }
    $script:hwnd = $h; $script:pid0 = $x.Id; $script:p = $x
    [Drv]::SetMain($h); [Drv]::Init($h); return [bool]([Drv]::SearchEl -and [Drv]::Footer)
}
function ShowFromTray {
    $x = Procs | Select-Object -First 1; if (-not $x) { $script:showInfo = '실행 중인 앱 없음'; return 'none' }
    $pidA = $x.Id
    [Drv]::WinAltS()
    $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 8000 -and (MainOf $pidA) -eq [IntPtr]::Zero) { [Drv]::Wait(100) }
    if ((MainOf $pidA) -ne [IntPtr]::Zero) { $script:showInfo = ("Win+Alt+S 로 {0:N1}초 만에 열림 (PID {1})" -f ($sw.ElapsedMilliseconds / 1000), $pidA); return 'hotkey' }
    $hk = $sw.ElapsedMilliseconds
    Start-Process -FilePath $exe
    $sw = [Diagnostics.Stopwatch]::StartNew(); $hit = $null
    while ($sw.ElapsedMilliseconds -lt 10000 -and -not $hit) { foreach ($q in (Procs)) { if ((MainOf $q.Id) -ne [IntPtr]::Zero) { $hit = $q } }; [Drv]::Wait(100) }
    [Drv]::Wait(2000)
    $alive = [bool](Get-Process -Id $pidA -ErrorAction SilentlyContinue)
    $script:showInfo = ("Win+Alt+S 로 {0:N1}초 동안 안 열림 → exe 다시 실행 → 창 연 PID {1} (처음 PID {2} 아직 실행 중 {3}) · 지금 HdrTracer 프로세스 {4}" -f ($hk / 1000), $(if ($hit) { $hit.Id } else { '없음' }), $pidA, $alive, (@(Procs | ForEach-Object { "$($_.Id)@$($_.StartTime.ToString('HH:mm:ss'))" }) -join ', '))
    if (-not $hit) { return 'fail' }
    if ($hit.Id -ne $pidA) { return 'other' }
    return 'exe'
}
function IconChecks([string]$tag) {
    [Drv]::ParkCorner(); [Drv]::Wait(1500)
    New-Item -ItemType Directory -Force -Path $shots | Out-Null
    $wi = [Drv]::WinIcon($hwnd, $exe)
    $tt = [Drv]::Title($hwnd)
    $tb = [Drv]::TaskbarButton($tt)
    $tbm = $null
    if ($tb) { $q = [Drv]::MatchAt($exe, $tb[0], $tb[1], $tb[2], $tb[3], (Join-Path $shots "$tag-taskbar.png")) -split '\|'; $tbm = [pscustomobject]@{ App = [int]$q[0]; Gen = [int]$q[1]; Size = $q[2] } }
    [void][Drv]::Fg($hwnd); [Drv]::Wait(300)
    [Drv]::AltDown(); [Drv]::Wait(80); [Drv]::TapKey(0x09); [Drv]::Wait(1200)
    $at = $null; $sw = [Diagnostics.Stopwatch]::StartNew(); while (-not $at -and $sw.ElapsedMilliseconds -lt 3000) { $at = [Drv]::AltTabItem($tt); if (-not $at) { [Drv]::Wait(200) } }; $atm = $null
    if ($at) { $hh = [math]::Min($at[3], [int](56 * [Drv]::Scale)); $q = [Drv]::MatchAt($exe, $at[0], $at[1], $at[2], $hh, (Join-Path $shots "$tag-alttab.png")) -split '\|'; $atm = [pscustomobject]@{ App = [int]$q[0]; Gen = [int]$q[1]; Size = $q[2] } }
    $atDiag = $(if (-not $at) { [Drv]::DiagTop() } else { '' })
    [Drv]::TapKey(0x1B); [Drv]::Wait(150); [Drv]::AltUp(); [Drv]::Wait(500)
    if (-not $tb) { Info ("작업 표시줄에서 HdrTracer 단추를 못 찾음 · 보인 단추: {0}" -f [Drv]::TaskbarNames()) }
    if (-not $at) { Info ("Alt+Tab 에서 HdrTracer 항목을 못 찾음 · 보인 창: {0}" -f $atDiag) }
    [void][Drv]::Fg($hwnd)
    return [pscustomobject]@{ Win = $wi; Tb = $tbm; At = $atm; WinOk = ($wi -match '큰=있음' -and $wi -match '작은=있음' -or $wi -match '클래스=있음') }
}
function IconOk($m) { return ($m -and $m.App -le 35 -and $m.App + 15 -lt $m.Gen) }
function IconTxt($m) { if (-not $m) { return '찾지 못함' }; return ("앱 아이콘과 차이 {0} · 빈(기본) 아이콘과 차이 {1} · {2}px" -f $m.App, $m.Gen, $m.Size) }
function Flash([int]$id) { return @([Drv]::HookFlashes($id)) }
function RunUninstaller {
    $keys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    return @(Get-ItemProperty $keys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'HdrTracer*' })
}

$logf = 'D:\VSCWorkSpace\HdrTracer_C#\_work\autostart_check_log.txt'
try { Start-Transcript -LiteralPath $logf -Append -ErrorAction Stop | Out-Null } catch { }
$keep = $null
if ($Reset) { if (Test-Path -LiteralPath $stf) { try { $keep = Get-Content -LiteralPath $stf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { } }; Remove-Item -LiteralPath $stf -Force -ErrorAction SilentlyContinue; "진행 상태를 지움 → 처음(1단계)부터 다시 시작 (처음 자동 실행 상태 · 설정 백업은 첫 실행 것을 유지)" }
$state = $null
if (Test-Path -LiteralPath $stf) { try { $state = Get-Content -LiteralPath $stf -Raw -Encoding UTF8 | ConvertFrom-Json; $state.Results = @($state.Results) } catch { $state = $null } }
if (-not $state) { $state = [pscustomobject]@{ Phase = 1; Results = @(); OrigXml = ''; OrigOn = $false; Exe = $exe; Started = (Get-Date).ToString('s'); Kept = $false }; if ($keep) { $state.OrigOn = [bool]$keep.OrigOn; $state.OrigXml = "$($keep.OrigXml)"; $state.Kept = $true } }
$exe = $state.Exe
$boot = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
"=== 9-1 자동 실행 확인 · $($state.Phase)단계 / 4단계 (부팅 시각 $($boot.ToString('MM-dd HH:mm:ss'))) ==="

if ($state.Phase -eq 1) {
    ">>> 앱을 켜 두고 창을 띄워 둔다. 터미널은 관리자. 약 2분, 그동안 마우스 · 키보드를 건드리지 않는다"
    ">>> 이 단계 끝에 재부팅을 요청한다. 모두 4단계이며 재부팅 2번 · 제거 후 재설치 1번이 들어간다 (각 단계 끝에 할 일을 알려 줌)"
    Read-Host "준비됐으면 Enter"
    if (-not (Attach)) { "HdrTracer 창을 찾지 못함 → 앱 창을 띄운 뒤 다시 실행"; return }
    if (-not (Test-Path -LiteralPath $exe)) { try { $exe = $p.MainModule.FileName; $state.Exe = $exe } catch { } }
    if (@(StrayDlgs).Count -gt 0 -or [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { "앱에 대화 상자 · 설정 창이 떠 있음 → 닫고 다시 실행"; return }
    if (-not ($state.Kept -and (Test-Path -LiteralPath $bak))) { Copy-Item -LiteralPath $cfg -Destination $bak -Force }
    $t0 = TaskObj
    if ($t0 -and -not $state.Kept) { $state.OrigOn = $true; $state.OrigXml = (Export-ScheduledTask -TaskName $task); Info "처음부터 작업이 등록돼 있음 → 마지막 단계에서 그대로 되돌림" }
    Info ("앱 경로 '{0}' · 관리자 권한 {1} · 설정 백업 '{2}'" -f $exe, [Drv]::Elevated($pid0), $bak)
    Save

    ""
    "[1] 설정에 'Windows 시작 시 자동 실행' 토글이 보인다 (기본 OFF) / [2] 다시 열면 실제 등록 상태와 일치"
    if ($t0) { Unregister-ScheduledTask -TaskName $task -Confirm:$false; [Drv]::Wait(500) }
    $h = Open 'key'
    $tt = [Drv]::TextOfId($h, 'AutoStartTitle'); $r = [Drv]::RectIn($h, 'AutoStartCheckBox'); $c0 = [Drv]::GetCheck($h, 'AutoStartCheckBox')
    Cancel $h
    Rec 1 ($tt -match '자동 실행' -and $r -and $c0 -eq 0) ("제목 '{0}' · 토글 보임 {1} · 작업이 없을 때 토글 {2} (기대: 0 = OFF)" -f $tt, [bool]$r, $c0)
    $s = SetT 'AutoStartCheckBox' $true; [Drv]::Wait(800)
    $on1 = [bool](TaskObj)
    $h = Open 'key'; $c1 = [Drv]::GetCheck($h, 'AutoStartCheckBox'); Cancel $h
    Unregister-ScheduledTask -TaskName $task -Confirm:$false -ErrorAction SilentlyContinue; [Drv]::Wait(500)
    $h = Open 'key'; $c2 = [Drv]::GetCheck($h, 'AutoStartCheckBox'); Cancel $h
    $s = SetT 'AutoStartCheckBox' $false; [Drv]::Wait(800); $off3 = -not (TaskObj)
    $h = Open 'key'; $c3 = [Drv]::GetCheck($h, 'AutoStartCheckBox'); Cancel $h
    Rec 2 ($on1 -and $c1 -eq 1 -and $c2 -eq 0 -and $off3 -and $c3 -eq 0) ("ON·확인 → 작업 있음 {0} · 다시 열면 {1} / 스크립트가 작업을 직접 지움 → 다시 열면 {2} / OFF·확인 → 작업 없음 {3} · 다시 열면 {4} (기대: True·1 / 0 / True·0)" -f $on1, $c1, $c2, $off3, $c3)

    ""
    "[3] ON → 확인 → 작업 스케줄러에 'HdrTracer AutoStart' (가장 높은 권한 · 로그온할 때 · 설치 폴더 exe · 인자 --autostart)"
    $s = SetT 'AutoStartCheckBox' $true; [Drv]::Wait(800)
    $d = TaskDesc
    if (-not $d) { Rec 3 $false "작업이 생기지 않음" }
    else {
        $same = [IO.Path]::GetFullPath($d.Cmd) -eq [IO.Path]::GetFullPath($exe)
        Rec 3 ($d.RunLevel -eq 'HighestAvailable' -and $d.Logon -ge 1 -and $same -and "$($d.Args)" -match '(^|\s)--autostart(\s|$)') ("권한 '{0}' · 트리거 '{1}' (로그온 {2}개, 사용자 {3}) · 동작 '{4}' {5} (설치 exe 와 같음 {6})" -f $d.RunLevel, $d.Triggers, $d.Logon, $d.User, $d.Cmd, $d.Args, $same)
    }


    ""
    "[12] 인자 없이 등록된 예전 작업은 앱을 실행하면 --autostart 로 다시 등록된다"
    if (-not $d) { Tool "작업이 없어 [12] 를 잴 수 없음" }
    else {
        $oldA = New-ScheduledTaskAction -Execute $exe
        Set-ScheduledTask -TaskName $task -Action $oldA -ErrorAction SilentlyContinue | Out-Null
        $d0 = TaskDesc
        Info ("예전 방식으로 바꿈: 동작 '{0}' 인자 '{1}'" -f $d0.Cmd, $d0.Args)
        if (-not (ExitApp)) { Tool "앱을 끄지 못함" }
        else {
            $null = LaunchWait; [void](WaitReady2 120)
            $sw = [Diagnostics.Stopwatch]::StartNew(); $d1 = TaskDesc
            while ($sw.Elapsed.TotalSeconds -lt 20 -and "$($d1.Args)" -notmatch '--autostart') { [Drv]::Wait(500); $d1 = TaskDesc }
            Rec 12 ("$($d1.Args)" -match '(^|\s)--autostart(\s|$)' -and $d1.RunLevel -eq 'HighestAvailable' -and $d1.Logon -ge 1) ("앱을 다시 실행하고 {0:N1}초 뒤: 동작 '{1}' 인자 '{2}' · 권한 '{3}' · 로그온 트리거 {4}개" -f $sw.Elapsed.TotalSeconds, $d1.Cmd, $d1.Args, $d1.RunLevel, $d1.Logon)
        }
    }
    ""
    "[6] 직접 실행하면 작업 표시줄 단추가 깜빡이지 않는다 / [9] 직접 실행 시 작업 표시줄 아이콘 정상 / [8] Alt+Tab 아이콘 / [7] 트레이로 숨겼다 다시 열기"
    $lnk = $null
    $sh = New-Object -ComObject WScript.Shell
    foreach ($dir in @([Environment]::GetFolderPath('CommonPrograms'), [Environment]::GetFolderPath('Programs'), [Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory'))) {
        if (-not $lnk -and $dir) { $lnk = Get-ChildItem -LiteralPath $dir -Filter *.lnk -Recurse -ErrorAction SilentlyContinue | Where-Object { try { [IO.Path]::GetFullPath($sh.CreateShortcut($_.FullName).TargetPath) -eq [IO.Path]::GetFullPath($exe) } catch { $false } } | Select-Object -First 1 }
    }
    if (-not [Drv]::HookStart()) { Tool "작업 표시줄 깜빡임 감시를 시작하지 못함" }
    elseif (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
    else {
        [Drv]::HookClear()
        if ($lnk) { Start-Process -FilePath $lnk.FullName } else { Start-Process -FilePath $exe }
        [void](AttachWait 30000)
        if (-not [Drv]::SearchEl) { Tool "직접 실행한 앱 창을 찾지 못함" }
        else {
            [Drv]::Wait(10000)
            $fl = Flash $pid0
            Rec 6 ($fl.Count -eq 0) ("{0} 으로 실행 → 10초 동안 작업 표시줄 깜빡임 {1}번{2} (기대: 0)" -f $(if ($lnk) { "바로 가기 '$($lnk.Name)'" } else { 'exe' }), $fl.Count, $(if ($fl.Count) { " ($($fl -join ', '))" } else { '' }))
            $ic = IconChecks 'direct'
            Info "창 아이콘: $($ic.Win)"
            Rec 9 ((IconOk $ic.Tb) -and $ic.WinOk) ("직접 실행: 작업 표시줄 단추 {0}" -f (IconTxt $ic.Tb))
            Rec 8 (IconOk $ic.At) ("직접 실행: Alt+Tab 항목 {0}" -f (IconTxt $ic.At))
            $tray = (JKey 'MinimizeToTray').Value
            if (-not $tray) { $null = SetT 'TrayCheckBox' $true }
            [Drv]::HookClear()
            [Drv]::CloseWin($hwnd); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::Vis($hwnd)) { [Drv]::Wait(100) }
            $hid = -not [Drv]::Vis($hwnd); $alive = @(Procs).Count -eq 1
            $how = ShowFromTray; Info $script:showInfo; [void](AttachWait 15000); [Drv]::Wait(3000)
            $ic2 = IconChecks 'direct-tray'; $fl2 = Flash $pid0
            if (-not $tray) { $null = SetT 'TrayCheckBox' $false }
            Rec 7 ($hid -and $alive -and $how -in 'hotkey', 'exe' -and (IconOk $ic2.Tb) -and $ic2.WinOk) ("직접 실행 상태: X → 숨김 {0} · 실행 중 {1} → {2} 로 다시 열기 → 단추 {3} · 깜빡임 {4}번" -f $hid, $alive, $how, (IconTxt $ic2.Tb), $fl2.Count)
        }
    }
    [Drv]::HookStop()
    ""
    if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요 (1단계를 다시 하려면 -Reset)"; return }
    $state.Phase = 2; Save
    "1단계 끝 (자동 실행 ON 으로 둠). 다음:"
    "  1. 다른 작업을 저장하고 재부팅한다"
    "  2. 로그인한 뒤 HdrTracer 창을 열지 말고, VS Code 를 관리자로 열어 같은 명령을 실행한다"
    "     powershell -ExecutionPolicy Bypass -File D:\VSCWorkSpace\HdrTracer_C#\_work\autostart_check.ps1"
    return
}

if ($state.Phase -eq 2) {
    ">>> 재부팅 뒤 로그인한 상태. HdrTracer 창을 아직 열지 않았어야 한다. 약 1분, 마우스 · 키보드를 건드리지 않는다"
    Read-Host "준비됐으면 Enter"
    ""
    "[4] 재부팅 → 로그인하면 UAC 창 없이 HdrTracer 가 트레이에 자동 실행돼 있다"
    $x = Procs | Select-Object -First 1
    $again = [bool]$state.P2Tried
    if (-not $again) { $state | Add-Member -NotePropertyName P2Tried -NotePropertyValue $true -Force; Save }
    $vis0 = $(if ($x) { (Visible $x.Id).Count } else { 0 })
    if ($x -and -not $again -and $vis0 -gt 0) { $ans = Read-Host "HdrTracer 창이 이미 열려 있음. 지난번 이 스크립트 실행이 연 것이면 Enter, 직접 열었으면 n 입력 후 Enter"; if ($ans -ne 'n') { $again = $true } }
    if ($x -and $again -and $vis0 -gt 0) {
        Info "2단계를 다시 실행함: 지난번에 스크립트가 창을 이미 열어 둠 → X 로 트레이에 숨긴 뒤 계속 (창 0 은 지난 출력에서 확인된 값)"
        foreach ($w in (Visible $x.Id)) { [Drv]::CloseWin($w) }
        $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and (Visible $x.Id).Count) { [Drv]::Wait(100) }
    }
    if (-not $x) { Rec 4 $false ("부팅 {0} 뒤 HdrTracer 가 실행돼 있지 않음 · 작업 마지막 실행 {1} 결과 0x{2:X}" -f $boot, (Get-ScheduledTaskInfo -TaskName $task -ErrorAction SilentlyContinue).LastRunTime, (Get-ScheduledTaskInfo -TaskName $task -ErrorAction SilentlyContinue).LastTaskResult) }
    else {
        $ci = Get-CimInstance Win32_Process -Filter "ProcessId=$($x.Id)"
        $par = Get-CimInstance Win32_Process -Filter "ProcessId=$($ci.ParentProcessId)" -ErrorAction SilentlyContinue
        $parTxt = $(if ($par) { "$($par.Name) $(if ($par.CommandLine -match '-s\s+(\w+)') { "($($Matches[1]))" })" } else { '(끝남)' })
        $ti = Get-ScheduledTaskInfo -TaskName $task -ErrorAction SilentlyContinue
        $ex0 = Get-Process explorer -ErrorAction SilentlyContinue | Sort-Object StartTime | Select-Object -First 1
        $el = [Drv]::Elevated($x.Id); $vis = $(if ($again -and $vis0 -gt 0) { 0 } else { $vis0 })
        $byTask = $ti -and $ti.LastRunTime -ge $boot -and [math]::Abs(($ti.LastRunTime - $x.StartTime).TotalSeconds) -lt 30
        $consent = @(Get-Process consent -ErrorAction SilentlyContinue).Count
        $trayN = @(([Drv]::TrayNames('HdrTracer') -split ' / ') | Where-Object { $_ -and $_ -notmatch 'Visual Studio Code|HdrTracer_C#' }) -join ' / '
        Rec 4 ($el -eq 1 -and $vis -eq 0 -and $byTask -and $consent -eq 0) ("시작 {0:HH:mm:ss} (로그인 탐색기 시작 {1:HH:mm:ss}) · 부모 {2} · 작업 실행 기록으로 시작 {3} · 관리자 {4} · 보이는 창 {5} · 지금 떠 있는 UAC 창 {6} (기대: 작업으로 시작 · 관리자 1 · 창 0 · UAC 0)" -f $x.StartTime, $ex0.StartTime, $parTxt, $byTask, $el, $vis, $consent)
        Info ("트레이 영역에서 찾은 HdrTracer: {0}" -f $(if ($trayN) { $trayN } else { '보이는 트레이에 없음 (숨긴 아이콘 영역에 있으면 화면 밖이라 판정에서 제외)' }))

        ""
        "[5] 자동 실행 상태에서 창을 열면 작업 표시줄 단추 아이콘 정상 / [8] Alt+Tab / [7] 트레이로 숨겼다 다시 열기"
        [void][Drv]::HookStart(); [Drv]::HookClear()
        $how = ShowFromTray
        Info $script:showInfo
        if ($how -eq 'fail') { Tool "트레이의 앱 창을 열지 못함 (Win+Alt+S · exe 다시 실행 모두)" }
        elseif ($how -eq 'other') { Rec 5 $false ("자동 실행된 프로세스가 아닌 새 프로세스가 창을 띄움 → 자동 실행 상태의 단추를 확인할 수 없음 ({0})" -f $script:showInfo) }
        elseif (-not (AttachWait 15000)) { Tool ("{0} 로 창은 열렸으나 15초 안에 검색창 · 하단을 찾지 못함 · 창 {1}" -f $how, (@(Visible $x.Id | ForEach-Object { [Drv]::Info($_) }) -join ' / ')) }
        else {
            [Drv]::Wait(10000)
            $fl = Flash $pid0
            $ic = IconChecks 'auto'
            Info "창 아이콘: $($ic.Win)"
            Info ("{0} 로 창을 연 뒤 10초 동안 단추 깜빡임 {1}번{2} (자동 실행일 때는 재시도 때문에 깜빡일 수 있음 · 판정 안 함)" -f $how, $fl.Count, $(if ($fl.Count) { " ($($fl -join ', '))" } else { '' }))
            Rec 5 ((IconOk $ic.Tb) -and $ic.WinOk) ("자동 실행: 작업 표시줄 단추 {0}" -f (IconTxt $ic.Tb))
            Rec 8 (IconOk $ic.At) ("자동 실행: Alt+Tab 항목 {0}" -f (IconTxt $ic.At))
            [Drv]::HookClear()
            [Drv]::CloseWin($hwnd); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::Vis($hwnd)) { [Drv]::Wait(100) }
            $hid = -not [Drv]::Vis($hwnd); $alive = @(Procs).Count -eq 1
            $how2 = ShowFromTray; Info $script:showInfo; [void](AttachWait 15000); [Drv]::Wait(3000)
            $ic2 = IconChecks 'auto-tray'; $fl2 = Flash $pid0
            Rec 7 ($hid -and $alive -and $how2 -in 'hotkey', 'exe' -and (IconOk $ic2.Tb) -and $ic2.WinOk) ("자동 실행 상태: X → 숨김 {0} · 실행 중 {1} → {2} 로 다시 열기 → 단추 {3} · 깜빡임 {4}번" -f $hid, $alive, $how2, (IconTxt $ic2.Tb), $fl2.Count)
        }
        [Drv]::HookStop()
    }
    if ($script:tool -eq 0 -and (AttachWait 15000)) {
        ""
        "[10] OFF → 확인 → 작업 스케줄러에서 작업이 사라진다 (재부팅 뒤 실행 안 됨은 3단계에서)"
        $s = SetT 'AutoStartCheckBox' $false; [Drv]::Wait(800)
        $gone = -not (TaskObj)
        Rec 10 $gone ("OFF·확인 → 작업 없음 {0}" -f $gone)
    }
    elseif ($script:tool -eq 0) { Tool "앱 창을 찾지 못해 자동 실행을 OFF 하지 못함" }
    ""
    if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요 (2단계에 머묾)"; return }
    $state.Phase = 3; Save
    "2단계 끝 (자동 실행 OFF 로 둠). 다음:"
    "  1. 재부팅한다"
    "  2. 로그인한 뒤 HdrTracer 를 실행하지 말고, VS Code 를 관리자로 열어 같은 명령을 실행한다"
    return
}

if ($state.Phase -eq 3) {
    ">>> 재부팅 뒤 로그인한 상태. HdrTracer 를 실행하지 않았어야 한다"
    ">>> 이 단계는 앱을 실행 → 자동 실행 ON → 앱 종료 → 제거 프로그램을 띄운다. 제거 창의 버튼은 직접 눌러 끝낸다 (화면 오른쪽 위 빨간 안내)"
    Read-Host "준비됐으면 Enter"
    ""
    "[10] OFF 상태로 재부팅하면 실행되지 않는다"
    $x = Procs | Select-Object -First 1
    $ti = Get-ScheduledTaskInfo -TaskName $task -ErrorAction SilentlyContinue
    Rec 10 (-not $x -and -not (TaskObj)) ("부팅 {0:HH:mm:ss} 뒤 HdrTracer 실행 중 {1}{2} · 작업 있음 {3} (기대: False · False)" -f $boot, [bool]$x, $(if ($x) { " (시작 $($x.StartTime.ToString('HH:mm:ss')))" } else { '' }), [bool]$ti)

    ""
    "[11] 토글 ON 상태에서 앱을 제거하면 스케줄러 작업도 함께 사라진다"
    if (-not $x) { $null = LaunchWait; [void](WaitReady2 120) }
    if (-not (Attach)) { Tool "앱 창을 찾지 못함" }
    else {
        $s = SetT 'AutoStartCheckBox' $true; [Drv]::Wait(800)
        $before = [bool](TaskObj)
        $u = @(RunUninstaller)
        if (-not $before) { Rec 11 $false "ON 했는데 작업이 생기지 않아 확인 불가" }
        elseif ($u.Count -ne 1) { Tool ("제거 정보를 찾지 못함 (찾은 수 {0})" -f $u.Count) }
        elseif (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
        else {
            $un = $u[0].UninstallString; $unExe = $(if ($un -match '^"([^"]+)"') { $Matches[1] } else { ($un -split ' ')[0] })
            Info "제거 프로그램: $un"
            Start-Process -FilePath $unExe
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.Elapsed.TotalMinutes -lt 15 -and @(RunUninstaller).Count -gt 0) { [Drv]::Note(("HdrTracer 제거 창에서 직접 진행해 끝내 주세요 ({0}초)" -f [int](900 - $sw.Elapsed.TotalSeconds)), $true); [Drv]::Wait(1000) }
            [Drv]::NoteClose()
            [Drv]::Wait(2000)
            $done = @(RunUninstaller).Count -eq 0
            $left = [bool](TaskObj)
            if (-not $done) { Tool "15분 안에 제거가 끝나지 않음" }
            else { Rec 11 (-not $left) ("제거 전 작업 있음 {0} → 제거 뒤 작업 있음 {1} · exe 남음 {2} (기대: True → False)" -f $before, $left, (Test-Path -LiteralPath $exe)) }
        }
    }
    $state.Phase = 4; Save
    ""
    "3단계 끝. 다음:"
    "  1. 설치 프로그램(UI)으로 HdrTracer 를 다시 설치하고 앱을 실행해 창을 띄운다"
    "  2. VS Code(관리자)에서 같은 명령을 실행한다 → 설정 · 자동 실행 상태를 처음대로 되돌리고 전체 결과를 보여 준다"
    return
}

if ($state.Phase -eq 4) {
    ">>> 재설치 뒤 앱 창이 떠 있는 상태. 설정 파일을 처음 것으로 되돌리고 자동 실행 상태를 처음대로 맞춘다"
    Read-Host "준비됐으면 Enter"
    if (-not (Attach)) { "HdrTracer 창을 찾지 못함 → 앱 창을 띄운 뒤 다시 실행"; return }
    $ok = $false
    if (ExitApp) { if (Test-Path -LiteralPath $bak) { New-Item -ItemType Directory -Force -Path (Split-Path $cfg) | Out-Null; Copy-Item -LiteralPath $bak -Destination $cfg -Force }; $null = LaunchWait; [void](WaitReady2 120); $ok = Attach }
    if (-not $ok) { "앱을 다시 실행하지 못함 → 직접 실행한 뒤 이 명령을 다시 실행"; return }
    if ($state.OrigOn) { if (-not (TaskObj)) { Register-ScheduledTask -TaskName $task -Xml $state.OrigXml -Force | Out-Null } }
    else { if (TaskObj) { $null = SetT 'AutoStartCheckBox' $false; [Drv]::Wait(800) } }
    $j = J
    $same = (Test-Path -LiteralPath $bak) -and (($j | ConvertTo-Json -Depth 10 -Compress) -eq ((Get-Content -LiteralPath $bak -Raw -Encoding UTF8 | ConvertFrom-Json) | ConvertTo-Json -Depth 10 -Compress))
    ""
    "[정리] 설정 파일 처음과 같음 $same · 검색 기록 $(@($j.SearchHistory | Where-Object { $_ }).Count)개 · 자동 실행 작업 있음 $([bool](TaskObj)) (처음 $($state.OrigOn))"
    ""
    "=== 9-1 전체 결과 ==="
    $all = @($state.Results)
    foreach ($r in ($all | Sort-Object { [int]$_.K }, Phase)) { "  [{0}] [{1}] {2}단계 · {3}" -f $(if ($r.Ok) { '정상' } else { '실패' }), $r.K, $r.Phase, $r.Msg }
    $bad = @($all | Where-Object { -not $_.Ok }).Count
    $miss = @(1..11 | Where-Object { $k = "$_"; -not ($all | Where-Object { $_.K -eq $k }) })
    ""
    if ($miss.Count) { "판정 보류: 결과가 없는 항목 [$($miss -join ', ')] - 이 출력을 보내 주세요" }
    elseif ($bad -eq 0) { "판정: 정상 - 9-1 11개 항목이 모두 기대대로 동작한다" }
    else { "판정: 실패 $bad 곳 - 이 출력을 보내 주세요" }
    if ($same) { Remove-Item -LiteralPath $bak, $stf -Force -ErrorAction SilentlyContinue }
    "사진: $shots (작업 표시줄 · Alt+Tab 에서 잰 부분)"
}
