param([string]$Only = '')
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

    public static string ElName(string id)
    {
        var e = El(id);
        if (e == null) return "";
        try { return e.Current.Name ?? ""; } catch { return ""; }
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

    public static string ItemTexts(string name)
    {
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty || r.Top < lr.Top - 2 || r.Bottom > lr.Bottom + 2) continue;
                var t = Texts(it);
                if (t.Contains(name)) return string.Join(" · ", t);
            }
        }
        catch { }
        return null;
    }

    public static string[] VisTexts()
    {
        var items = new List<KeyValuePair<double, string>>();
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                var r = it.Current.BoundingRectangle;
                if (r.IsEmpty || r.Top < lr.Top - 2 || r.Bottom > lr.Bottom + 2) continue;
                items.Add(new KeyValuePair<double, string>(r.Top, string.Join(" · ", Texts(it))));
            }
        }
        catch { }
        items.Sort((a, b) => a.Key.CompareTo(b.Key));
        var res = new string[items.Count];
        for (int i = 0; i < items.Count; i++) res[i] = items[i].Value;
        return res;
    }
}
'@

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;

public static class Chk
{
    [StructLayout(LayoutKind.Sequential, Pack = 4)]
    struct BHFI
    {
        public uint Attr; public long C; public long A; public long W;
        public uint Serial; public uint SizeHigh; public uint SizeLow; public uint Links; public uint IdxHigh; public uint IdxLow;
    }
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CreateFileW(string name, uint access, uint share, IntPtr sa, uint disp, uint flags, IntPtr tmpl);
    [DllImport("kernel32.dll", SetLastError = true)]
    static extern bool GetFileInformationByHandle(IntPtr h, out BHFI info);
    [DllImport("kernel32.dll")]
    static extern bool CloseHandle(IntPtr h);

    static int Links(string p)
    {
        IntPtr h;
        try { h = CreateFileW(p, 0x80, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero); } catch { return -1; }
        if (h == new IntPtr(-1) || h == IntPtr.Zero) return -1;
        try { BHFI i; return GetFileInformationByHandle(h, out i) ? (int)i.Links : -1; } catch { return -1; } finally { CloseHandle(h); }
    }

    public static List<string[]> Read(string file)
    {
        var rows = new List<string[]>();
        using (var sr = new StreamReader(file, Encoding.UTF8))
        {
            sr.ReadLine();
            string line;
            while ((line = sr.ReadLine()) != null)
            {
                if (line.Length == 0) continue;
                rows.Add(Split(line));
            }
        }
        return rows;
    }

    public static string[] Split(string line)
    {
        var f = new List<string>(4);
        var sb = new StringBuilder();
        bool q = false;
        for (int i = 0; i < line.Length; i++)
        {
            char c = line[i];
            if (q)
            {
                if (c == '"') { if (i + 1 < line.Length && line[i + 1] == '"') { sb.Append('"'); i++; } else q = false; }
                else sb.Append(c);
            }
            else if (c == '"') q = true;
            else if (c == ',') { f.Add(sb.ToString()); sb.Length = 0; }
            else sb.Append(c);
        }
        f.Add(sb.ToString());
        return f.ToArray();
    }

    public static string[] SizeCheck(string file, string prefix)
    {
        var rows = Read(file);
        int n = 0, outside = 0, noSize = 0, unread = 0, used = 0, eq = 0, bad = 0, zeroBad = 0, multi = 0, multiEq = 0, maxLinks = 0, inv = 0, realZero = 0;
        long prev = long.MaxValue;
        string maxP = "";
        var badEx = new List<string>();
        var invEx = new List<string>();
        string prevP = null;
        foreach (var r in rows)
        {
            n++;
            if (r.Length < 3) { noSize++; continue; }
            string p = r[1];
            long app;
            if (!long.TryParse(r[2], out app)) { noSize++; continue; }
            if (app > prev) { inv++; if (invEx.Count < 3) invEx.Add(prevP + " " + prev.ToString("N0") + " B → " + p + " " + app.ToString("N0") + " B"); }
            prev = app; prevP = p;
            if (!p.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) outside++;
            long disk;
            try { var fi = new FileInfo(p); if (!fi.Exists) { unread++; continue; } disk = fi.Length; } catch { unread++; continue; }
            used++;
            int l = Links(p);
            if (l > 1) multi++;
            if (l > maxLinks) { maxLinks = l; maxP = p; }
            if (disk == 0 && app == 0) realZero++;
            if (app == disk) { eq++; if (l > 1) multiEq++; }
            else
            {
                bad++;
                if (app == 0) zeroBad++;
                if (badEx.Count < 5) badEx.Add(p + " (앱 " + app.ToString("N0") + " B / 디스크 " + disk.ToString("N0") + " B / 하드링크 " + l + "개)");
            }
        }
        return new string[] {
            n.ToString(), used.ToString(), eq.ToString(), bad.ToString(), zeroBad.ToString(), multi.ToString(), multiEq.ToString(),
            maxLinks.ToString(), maxP, inv.ToString(), unread.ToString(), noSize.ToString(), outside.ToString(), realZero.ToString(),
            string.Join(" / ", badEx), string.Join(" / ", invEx) };
    }

    public static string Header(string path)
    {
        try
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite))
            using (var br = new BinaryReader(fs))
                return br.ReadUInt32().ToString("X8") + "|" + br.ReadInt32();
        }
        catch { return null; }
    }

    public static bool SetVersion(string path, int v)
    {
        try
        {
            using (var fs = new FileStream(path, FileMode.Open, FileAccess.ReadWrite, FileShare.None))
            {
                fs.Position = 4;
                var b = BitConverter.GetBytes(v);
                fs.Write(b, 0, 4);
            }
            return true;
        }
        catch { return false; }
    }

    static string Fmt(DateTime d) { return d.ToString("yy-MM-dd HH:mm"); }

    static FileInfo Fi(string p)
    {
        var fi = new FileInfo(p.Length >= 248 && !p.StartsWith(@"\\?\") ? @"\\?\" + p : p);
        return fi;
    }

    public static string[] ZeroCheck(string file, DateTime since)
    {
        var rows = Read(file);
        int n = 0, zero = 0, used = 0, bad = 0, skipNew = 0, unread = 0, dirs = 0, journal = 0, journalBad = 0;
        var ex = new List<string>();
        var jx = new List<string>();
        foreach (var r in rows)
        {
            n++;
            if (r.Length < 3 || r[2] != "0") continue;
            zero++;
            string p = r[1];
            FileInfo fi;
            try { fi = Fi(p); if (!fi.Exists) { if (Directory.Exists(p)) dirs++; else unread++; continue; } } catch { unread++; continue; }
            long len; DateTime w;
            try { len = fi.Length; w = fi.LastWriteTime; } catch { unread++; continue; }
            bool isJ = r[0].IndexOf("journal", StringComparison.OrdinalIgnoreCase) >= 0;
            if (isJ) journal++;
            if (len == 0) { used++; continue; }
            if (w >= since) { skipNew++; continue; }
            used++;
            bad++;
            if (isJ) journalBad++;
            if (ex.Count < 5) ex.Add(p + " (앱 0 B / 디스크 " + len.ToString("N0") + " B · " + Fmt(w) + ")");
        }
        return new string[] { n.ToString(), zero.ToString(), used.ToString(), bad.ToString(), skipNew.ToString(), unread.ToString(), dirs.ToString(), journal.ToString(), journalBad.ToString(), string.Join(" / ", ex) };
    }

    public static string[] LongCheck(string file, int minLen)
    {
        var rows = Read(file);
        int n = 0, longN = 0, used = 0, emptySize = 0, emptyDate = 0, badSize = 0, badDate = 0, unread = 0, maxLen = 0;
        var ex = new List<string>();
        string sample = "";
        foreach (var r in rows)
        {
            n++;
            if (r.Length < 4) continue;
            string p = r[1];
            if (p.Length < minLen) continue;
            longN++;
            if (p.Length > maxLen) maxLen = p.Length;
            bool es = r[2].Trim() == "", ed = r[3].Trim() == "";
            if (es) emptySize++;
            if (ed) emptyDate++;
            FileInfo fi;
            long len; DateTime w;
            try { fi = Fi(p); if (!fi.Exists) { unread++; continue; } len = fi.Length; w = fi.LastWriteTime; } catch { unread++; continue; }
            used++;
            long app;
            bool sOk = long.TryParse(r[2], out app) && app == len;
            bool dOk = r[3].Trim() == Fmt(w);
            if (!sOk) badSize++;
            if (!dOk) badDate++;
            if (sample == "") sample = p + " (" + p.Length + "자 · 앱 " + r[2] + " B · " + r[3] + " / 디스크 " + len.ToString() + " B · " + Fmt(w) + ")";
            if ((!sOk || !dOk) && ex.Count < 3) ex.Add(p + " (앱 '" + r[2] + "' B · '" + r[3] + "' / 디스크 " + len + " B · " + Fmt(w) + ")");
        }
        return new string[] { n.ToString(), longN.ToString(), used.ToString(), emptySize.ToString(), emptyDate.ToString(), badSize.ToString(), badDate.ToString(), unread.ToString(), maxLen.ToString(), sample, string.Join(" / ", ex) };
    }

    static string LP(string p) { return p.StartsWith(@"\\?\") ? p : @"\\?\" + p; }

    static Dictionary<string, int> gid;

    public static int LoadNames(string file)
    {
        gid = new Dictionary<string, int>(StringComparer.Ordinal);
        string prev = null;
        int g = 0;
        foreach (var r in Read(file))
        {
            if (r.Length < 2) continue;
            string k = Loose(r[0]);
            if (prev == null || k != prev) { g++; prev = k; }
            gid[r[1]] = g;
        }
        return gid.Count;
    }

    static string Loose(string n) { return n.ToLowerInvariant().Replace("-", "").Replace("'", ""); }

    static HashSet<string> folders;

    public static int LoadFolders(string file)
    {
        folders = new HashSet<string>(StringComparer.Ordinal);
        foreach (var r in Read(file)) if (r.Length >= 2) folders.Add(r[1]);
        return folders.Count;
    }

    static int Gid(string p) { int g; return gid != null && gid.TryGetValue(p, out g) ? g : -1; }

    public static string[] SizeAscOrder(string file)
    {
        var rows = Read(file);
        int n = rows.Count, b = 0, dirsLater = 0, dirInv = 0, z = 0, zInv = 0, missing = 0, hy = 0;
        var ex = new List<string>();
        int i = 0, last = -1;
        string lastName = null;
        for (; i < n; i++)
        {
            var r = rows[i];
            if (!folders.Contains(r[1])) break;
            b++;
            int g = Gid(r[1]);
            if (g < 0) { missing++; continue; }
            if (g < last) { dirInv++; if (ex.Count < 4) ex.Add("폴더: '" + lastName + "' 다음에 '" + r[0] + "' (" + r[1] + ")"); }
            else if (g == last && !string.Equals(lastName, r[0], StringComparison.OrdinalIgnoreCase)) hy++;
            last = g; lastName = r[0];
        }
        string firstFile = i < n ? rows[i][1] + " " + rows[i][2] + " B" : "";
        last = -1; lastName = null;
        for (; i < n; i++)
        {
            var r = rows[i];
            if (r.Length < 3 || r[2] != "0") break;
            if (folders.Contains(r[1])) { dirsLater++; continue; }
            z++;
            int g = Gid(r[1]);
            if (g < 0) { missing++; continue; }
            if (g < last) { zInv++; if (ex.Count < 8) ex.Add("0 B: '" + lastName + "' 다음에 '" + r[0] + "' (" + r[1] + ")"); }
            else if (g == last && !string.Equals(lastName, r[0], StringComparison.OrdinalIgnoreCase)) hy++;
            last = g; lastName = r[0];
        }
        return new string[] { n.ToString(), b.ToString(), dirInv.ToString(), z.ToString(), zInv.ToString(), dirsLater.ToString(), missing.ToString(), firstFile, string.Join(" / ", ex), hy.ToString(), folders.Count.ToString() };
    }

    public static string[] DriveOrder(string file)
    {
        var rows = Read(file);
        int n = rows.Count, inv = 0, driveInv = 0, missing = 0, drives = 0, hy = 0;
        var hx = new List<string>();
        var ex = new List<string>();
        string drv = null, lastName = null;
        int last = -1;
        foreach (var r in rows)
        {
            string d = r[1].Length >= 2 ? r[1].Substring(0, 2).ToUpperInvariant() : "";
            if (d != drv)
            {
                if (drv != null && string.CompareOrdinal(d, drv) < 0) driveInv++;
                drv = d; drives++; last = -1; lastName = null;
            }
            int g = Gid(r[1]);
            if (g < 0) { missing++; continue; }
            if (g < last) { inv++; if (ex.Count < 4) ex.Add(d + " '" + lastName + "' 다음에 '" + r[0] + "' (" + r[1] + ")"); }
            else if (g == last && !string.Equals(lastName, r[0], StringComparison.OrdinalIgnoreCase)) { hy++; if (hx.Count < 3) hx.Add("'" + lastName + "' → '" + r[0] + "'"); }
            last = g; lastName = r[0];
        }
        return new string[] { n.ToString(), drives.ToString(), driveInv.ToString(), inv.ToString(), missing.ToString(), string.Join(" / ", ex), hy.ToString(), string.Join(" / ", hx) };
    }

    public static string[] Stable(string f1, string f2, string probeMark, bool checkTime, DateTime since)
    {
        var a = Read(f1);
        var b = Read(f2);
        var kb = new Dictionary<string, int>(StringComparer.Ordinal);
        var vb = new Dictionary<string, string>(StringComparer.Ordinal);
        int probes = 0;
        for (int i = 0; i < b.Count; i++)
        {
            var r = b[i];
            if (r[1].IndexOf(probeMark, StringComparison.OrdinalIgnoreCase) >= 0) { probes++; continue; }
            kb[r[1]] = i;
            vb[r[1]] = (r.Length > 2 ? r[2] : "") + "|" + (r.Length > 3 ? r[3] : "");
        }
        var seqA = new List<string>();
        int onlyA = 0, changed = 0, recent = 0;
        var keep = new HashSet<string>(StringComparer.Ordinal);
        foreach (var r in a)
        {
            string p = r[1];
            string v;
            if (!vb.TryGetValue(p, out v)) { onlyA++; continue; }
            if (v != (r.Length > 2 ? r[2] : "") + "|" + (r.Length > 3 ? r[3] : "")) { changed++; continue; }
            if (checkTime)
            {
                bool rec = false;
                try { var fi = new FileInfo(LP(p)); if (fi.Exists) rec = fi.LastWriteTime >= since; else { var di = new DirectoryInfo(LP(p)); if (di.Exists) rec = di.LastWriteTime >= since; } } catch { }
                if (rec) { recent++; continue; }
            }
            seqA.Add(p);
            keep.Add(p);
        }
        var seqB = new List<string>();
        foreach (var r in b) if (keep.Contains(r[1])) seqB.Add(r[1]);
        int diffPos = 0, first = -1;
        var ex = new List<string>();
        for (int i = 0; i < seqA.Count && i < seqB.Count; i++)
        {
            if (seqA[i] != seqB[i])
            {
                diffPos++;
                if (first < 0) first = i;
                if (ex.Count < 3) ex.Add((i + 1) + "번째: 전 '" + seqA[i] + "' / 후 '" + seqB[i] + "'");
            }
        }
        int onlyB = b.Count - probes - (a.Count - onlyA);
        return new string[] { a.Count.ToString(), b.Count.ToString(), seqA.Count.ToString(), diffPos.ToString(), onlyA.ToString(), onlyB.ToString(), changed.ToString(), recent.ToString(), probes.ToString(), string.Join(" / ", ex) };
    }
}
'@

Add-Type -AssemblyName System.Windows.Forms

$script:fail = 0
$script:marks = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) { $script:marks++; if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" } }
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle())
}
function Go { return ($script:tool -eq 0) }

$exe = $null
try { $exe = $p.MainModule.FileName } catch { }
if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$cacheDir = Join-Path $env:LOCALAPPDATA 'HdrTracer\indexes'
$csv = Join-Path $env:TEMP 'hdr_st_check.csv'
$pid0 = $p.Id
$menuName = '결과 내보내기 (CSV)'
$dir = 'D:\새로고침확인'
$csv2 = Join-Path $env:TEMP 'hdr_st_check2.csv'
$csvN = Join-Path $env:TEMP 'hdr_st_names.csv'
$csvF = Join-Path $env:TEMP 'hdr_st_folders.csv'
$Qn = 'n'
$Qd = 'desktop.ini'
$Qs = @($Qn, "$Qn folder:", $Qd)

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
function SetSortTo([string]$col, [bool]$asc) {
    $want = "$col/$asc"
    for ($i = 0; $i -lt 3 -and (GetSort) -ne $want; $i++) {
        [void][Drv]::Fg($hwnd)
        if (-not (CloseHist)) { Tool "검색 기록 팝업이 닫히지 않아 헤더를 누르지 않음"; return $false }
        [Drv]::ClickId("Hdr$col"); [Drv]::Wait(1500)
    }
    return (GetSort) -eq $want
}
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function SearchFor([string]$q) {
    [void][Drv]::Fg($hwnd)
    if ([Drv]::GetSearch()) { [void][Drv]::SetSearch(''); [Drv]::Wait(800) }
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 30000) {
        [Drv]::Wait(40)
        $t = [Drv]::FooterText()
        if ($t -ne $prev -and $t -match '개\s*결과' -and $t -match 'ms\)') { [Drv]::Wait(800); return $true }
    }
    return $false
}
function ExportTo([string]$file) {
    if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force }
    [void][Drv]::Fg($hwnd)
    if (-not (CloseHist)) { return '검색 기록 팝업이 닫히지 않음' }
    $b = [Drv]::El('MenuDropdownButton')
    if (-not $b) { return '메뉴 버튼을 찾지 못함' }
    try { ([System.Windows.Automation.InvokePattern]$b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)).Invoke() } catch { [Drv]::ClickId('MenuDropdownButton') }
    $m = [Drv]::WaitMenu($pid0, $hwnd, 2500)
    if (-not $m) { return '메뉴가 뜨지 않음' }
    [Drv]::Wait(300)
    $it = $null
    try { $it = $m.FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.AndCondition((New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)), (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, $menuName))))) } catch { }
    if (-not $it) { [Drv]::Press(0x1B, $false); return "메뉴에서 '$menuName' 을 찾지 못함" }
    try { ([System.Windows.Automation.InvokePattern]$it.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)).Invoke() } catch { [Drv]::Press(0x1B, $false); return "메뉴 항목 '$menuName' 을 누르지 못함" }
    $dlg = [Drv]::WaitDialog($pid0, 5000)
    if (-not $dlg) { return '저장 창이 뜨지 않음' }
    Set-Clipboard -Value $file
    $err = [Drv]::SaveAs($dlg, $file)
    if ($err) { [void][Drv]::CloseDialogs($pid0); return "저장 창: $err" }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $len = -1
    while ($sw.Elapsed.TotalSeconds -lt 90) {
        if (Test-Path -LiteralPath $file) { $l = (Get-Item -LiteralPath $file).Length; if ($l -gt 0 -and $l -eq $len) { break }; $len = $l }
        [Drv]::Wait(700)
    }
    if (-not (Test-Path -LiteralPath $file)) { return '파일이 저장되지 않음' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::FooterText() -notmatch 'ms\)|총 [\d,]+개') { [Drv]::Wait(200) }
    return $null
}
function Prep([string]$q, [string]$col, [bool]$asc) {
    if (-not (SearchFor $q)) { Tool "'$q' 로 검색하지 못함"; return $false }
    if (-not (SetSortTo $col $asc)) { Tool "$col $(if ($asc) { '오름' } else { '내림' })차순으로 맞추지 못함 (지금 $(GetSort))"; return $false }
    [Drv]::Wait(1200)
    $e = ExportTo $csv
    if ($e) {
        Write-Host "    (CSV 저장 1번째 실패: $e → 메뉴 · 창을 닫고 다시 한다)"
        [void][Drv]::CloseDialogs($pid0)
        if ([Drv]::FindMenu($pid0, $hwnd)) { [Drv]::Press(0x1B, $false) }
        [Drv]::Wait(800)
        $e = ExportTo $csv
    }
    if ($e) { Tool "CSV 저장 실패: $e"; return $false }
    return $true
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
            [Drv]::SetMain($x.MainWindowHandle)
            $s2 = [Diagnostics.Stopwatch]::StartNew()
            do { [Drv]::Init($x.MainWindowHandle); if ([Drv]::SearchEl -and [Drv]::Footer) { return $x }; [Drv]::Wait(150) } while ($s2.ElapsedMilliseconds -lt 10000)
            return $null
        }
        Start-Sleep -Milliseconds 100
    }
    return $null
}
function WaitReady([double]$limit) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $banner = $false; $working = $false; $first = ''; $last = ''
    while ($sw.Elapsed.TotalSeconds -lt $limit) {
        $shown = [Drv]::Shown('StatusText')
        if ($shown) {
            $banner = $true
            $t = [Drv]::ElName('StatusText')
            if ($t) { if (-not $first) { $first = $t }; $last = $t; if ($t -match '진행 중') { $working = $true } }
        }
        if ([Drv]::SearchEnabled() -and -not $shown -and ($banner -or $sw.Elapsed.TotalSeconds -gt 3)) { break }
        [Drv]::Wait(100)
    }
    return [pscustomobject]@{ Ready = ([Drv]::SearchEnabled() -and -not [Drv]::Shown('StatusText')); Banner = $banner; Working = $working; First = $first; Last = $last }
}
$OnlyK = @($Only -split '[,\s]+' | Where-Object { $_ -ne '' } | ForEach-Object { [int]$_ })
function Want([int]$k) { return ($OnlyK.Count -eq 0 -or $OnlyK -contains $k) }
function Ms { $t = [Drv]::FooterText(); if ($t -match '\((\d+)\s*ms\)') { return [int]$Matches[1] } else { return -1 } }
$ColK = @{ Size = '크기'; Date = '수정 날짜'; Name = '이름'; Path = '경로'; Drive = '드라이브'; Kind = '종류' }
function Export2([string]$to) {
    $e = ExportTo $csv
    if ($e) { [void][Drv]::CloseDialogs($pid0); if ([Drv]::FindMenu($pid0, $hwnd)) { [Drv]::Press(0x1B, $false) }; [Drv]::Wait(800); $e = ExportTo $csv }
    if ($e) { Tool "CSV 저장 실패: $e"; return $false }
    Copy-Item -LiteralPath $csv -Destination $to -Force
    return $true
}
function Round([string]$label, [string]$q, [string]$col, [bool]$asc, [bool]$checkTime, [string]$mark, [scriptblock]$make, [int]$want, [bool]$screen) {
    $t0 = (Get-Date).AddSeconds(-2)
    if (-not (Prep $q $col $asc)) { return $null }
    $csvA = Join-Path $env:TEMP 'hdr_st_a.csv'
    Copy-Item -LiteralPath $csv -Destination $csvA -Force
    $cnt = Cnt
    [Drv]::Park()
    $vis0 = @([Drv]::VisTexts())
    & $make
    [Drv]::Wait(3000)
    $r = $null
    for ($k = 0; $k -lt 4; $k++) {
        if (-not (Export2 $csv2)) { return $null }
        $r = [Chk]::Stable($csvA, $csv2, $mark, $checkTime, $t0)
        if ([int]$r[8] -ge $want) { break }
        [Drv]::Wait(3000)
    }
    $vis1 = @([Drv]::VisTexts())
    if ([int]$r[8] -lt $want) { Tool ("{0}: 시험 파일을 만들고 15초가 지나도 CSV 에 새 줄이 {1}/{2}개 → 자동 새로고침이 돌지 않음{3}" -f $label, $r[8], $want, $(if ($q -eq $Qd) { " (설정에서 '숨김 · 시스템 항목 표시' 를 켰는지 확인)" } else { '' })); return $null }
    Mark ([int]$r[3] -eq 0 -and [int]$r[2] -gt 0) ("{0}: 자동 새로고침 전 {1:N0}줄 → 뒤 {2:N0}줄 (새 시험 줄 {3}개 들어옴) · 두 번 다 있고 값이 그대로인 {4:N0}줄의 순서가 달라진 자리 {5}{6} (기대: 0) · 뺀 줄: 그사이 사라짐 {7} · 새로 생김 {8} · 크기 · 날짜가 바뀜 {9}{10}" -f $label, [int]$r[0], [int]$r[1], $r[8], [int]$r[2], $r[3], $(if ([int]$r[3] -gt 0) { " (예: " + $r[9] + ")" } else { '' }), $r[4], $r[5], $r[6], $(if ($checkTime) { " · 디스크 수정 시각이 그사이 바뀜 $($r[7])" } else { '' }))
    if ($screen) {
        $a = @($vis0 | Where-Object { $_ -notmatch [regex]::Escape($mark) })
        $b = @($vis1 | Where-Object { $_ -notmatch [regex]::Escape($mark) })
        $same = ($a.Count -gt 0 -and ($a -join "`n") -eq ($b -join "`n"))
        $diff = @(for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count); $i++) { if ($a[$i] -ne $b[$i]) { "{0}줄째 전 '{1}' / 후 '{2}'" -f ($i + 1), $a[$i], $b[$i] } })
        Mark $same ("{0}: 화면에 보이는 {1}줄이 자동 새로고침 전후로 같다 {2}{3} (기대: 같다)" -f $label, $a.Count, $(if ($same) { '(같음)' } else { "(다른 줄 $($diff.Count)개)" }), $(if (-not $same) { " 예: " + (($diff | Select-Object -First 2) -join ' / ') } else { '' }))
    }
    return $csvA
}
function NewProbe([string]$tag) { $f = Join-Path $dir "hdrstn_probe_$tag.txt"; [IO.File]::WriteAllText($f, 'p') }
function SetSortFile([string]$col, [bool]$asc) {
    if (-not (ExitApp)) { Tool '메뉴로 앱을 종료하지 못함'; return $false }
    $txt = [IO.File]::ReadAllText($cfg)
    $new = $txt -replace '("SortColumn"\s*:\s*)"[^"]*"', ('$1"' + $col + '"')
    $new = $new -replace '("SortAscending"\s*:\s*)(true|false)', ('$1' + $(if ($asc) { 'true' } else { 'false' }))
    [IO.File]::WriteAllText($cfg, $new, (New-Object Text.UTF8Encoding $false))
    $x = LaunchWait
    if (-not $x) { "앱을 다시 켜지 못함 → 직접 켜 주세요"; $script:tool++; return $false }
    $script:hwnd = $x.MainWindowHandle; $script:pid0 = $x.Id
    [void](WaitReady 120)
    [Drv]::Wait(1500)
    return ((GetSort) -eq "$col/$asc")
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 8분)"
">>> 정렬마다 결과를 메뉴 → '결과 내보내기 (CSV)' 로 저장 → '$dir' 에 시험 파일을 만들어 자동 새로고침을 일으킴 → 다시 저장해 두 CSV 의 줄 순서를 비교한다"
">>> 'n' 정렬 순서가 이름순인지는 'n' 이름 오름차순 CSV 의 순서와 맞춰 본다"
">>> 'desktop.ini' 검색은 설정에서 '숨김 · 시스템 항목 표시' 를 켜 두어야 한다. 시험 파일: $dir\1~10\desktop.ini"
">>> 종류 정렬은 머리글이 없어서, 속도를 잴 때만 앱을 끄고 설정 파일의 정렬을 '종류' 로 바꿔 다시 켠다 (정렬 한 줄만 바꿈)"
">>> 끝나면 시험 폴더 · CSV 를 지우고, 기록에 새로 들어간 검색어를 지우고, 정렬 · 검색어를 되돌린다"
$bad = @($OnlyK | Where-Object { $_ -lt 1 -or $_ -gt 7 })
if ($bad.Count -gt 0) { "-Only 에는 1~7 만 쓴다 (받은 값: '$Only')"; return }
if ($OnlyK.Count -gt 0) { "이번에 볼 항목: [$($OnlyK -join '], [')]" }
if (Want 6) {
    $hid0 = $null
    try { $hid0 = (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json).ShowHiddenSystemItems } catch { }
    if ($hid0 -ne $true) { "[6] 은 설정에서 '숨김 · 시스템 항목 표시' 를 켜야 한다 (지금 ShowHiddenSystemItems: $hid0) → 앱 설정에서 켜고 다시 실행"; return }
}
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::El('HdrSize') -or -not [Drv]::El('HdrPath') -or -not [Drv]::El('HdrDrive')) { "검색창 · 하단 · 헤더를 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함"; return }
$q0 = [Drv]::GetSearch()
$sort0 = GetSort
$h0 = Hist
if (-not $script:histOk -or $sort0 -eq '?') { "설정 파일($cfg)을 읽지 못해 처음 검색 기록 · 정렬을 알 수 없음 → 시작하지 않음"; return }
if (-not ([IO.File]::ReadAllText($cfg) -match '"SortColumn"\s*:\s*"[^"]*"' -and [IO.File]::ReadAllText($cfg) -match '"SortAscending"\s*:\s*(true|false)')) { "설정 파일에서 정렬 줄을 찾지 못함 → 시작하지 않음"; return }
$newQ = @($Qs | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 정렬 $sort0 / 검색 기록 $($h0.Count)개"
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
[Drv]::Wait(1500)

""
"[준비] 'n' 이름 오름차순 CSV (이름순 비교 기준) · 'n folder:' CSV (폴더 판별 기준: 디스크로 물으면 접근이 막힌 시스템 폴더를 폴더로 알아보지 못한다)"
if ((Want 1) -or (Want 4)) { if (Prep $Qn 'Name' $true) {
    Copy-Item -LiteralPath $csv -Destination $csvN -Force
    $nn = [Chk]::LoadNames($csvN)
    "    {0:N0}줄" -f $nn
    if ($nn -lt 100000) { Tool "'n' 이름 CSV 가 $nn 줄 (기대: 66만 안팎)" }
} }
if ((Go) -and (Want 1)) {
    if (Prep "$Qn folder:" 'Name' $true) {
        Copy-Item -LiteralPath $csv -Destination $csvF -Force
        $nf = [Chk]::LoadFolders($csvF)
        "    'n folder:' {0:N0}줄" -f $nf
        if ($nf -lt 1000) { Tool "'n folder:' CSV 가 $nf 줄" }
    }
}

if ((Go) -and (Want 1)) {
    ""
    "[1] · [2] 'n' 크기 오름차순: 폴더가 이름순, 그다음 0 B 파일이 이름순 / 자동 새로고침이 돌아도 보이는 줄 · 순서가 그대로"
    $a = Round "'n' 크기 오름차순" $Qn 'Size' $true $false 'hdrstn_probe_Size' { NewProbe 'Size' } 1 $true
    if ($a) {
        $r = [Chk]::SizeAscOrder($a)
        Mark ([int]$r[1] -gt 0 -and [math]::Abs([int]$r[1] - [int]$r[10]) -le 20 -and [int]$r[2] -eq 0 -and [int]$r[3] -gt 0 -and [int]$r[4] -eq 0 -and [int]$r[5] -eq 0) ("{0:N0}줄: 맨 위 폴더 {1:N0}줄 (폴더 $('{0:N0}' -f [int]$r[10])개) 중 이름순이 아닌 자리 {2} · 그다음 0 B 파일 {3:N0}줄 중 이름순이 아닌 자리 {4} · 0 B 구간에 낀 폴더 {5} · 이름 CSV 에 없는 줄 {6} · 0 B 다음 첫 파일 '{7}'{8} (기대: 폴더 수만큼 · 0 · 0 · 0) · 참고: 이름이 '-' · ''' 만 다른 이웃 {9}쌍 (앱 이름 비교가 같은 이름으로 본다)" -f [int]$r[0], [int]$r[1], $r[2], [int]$r[3], $r[4], $r[5], $r[6], $r[7], $(if ($r[8]) { " / 예: " + $r[8] } else { '' }), $r[9])
    }
}
if ((Go) -and (Want 3)) {
    ""
    "[3] 'n' 경로 정렬: 자동 새로고침해도 줄 순서가 그대로"
    [void](Round "'n' 경로 오름차순" $Qn 'Path' $true $false 'hdrstn_probe_Path' { NewProbe 'Path' } 1 $false)
}
if ((Go) -and (Want 4)) {
    ""
    "[4] 'n' 드라이브 정렬: 같은 드라이브 안에서 이름순 · 자동 새로고침해도 그대로"
    $a = Round "'n' 드라이브 오름차순" $Qn 'Drive' $true $false 'hdrstn_probe_Drive' { NewProbe 'Drive' } 1 $false
    if ($a) {
        $r = [Chk]::DriveOrder($a)
        Mark ([int]$r[2] -eq 0 -and [int]$r[3] -eq 0) ("{0:N0}줄 · 드라이브 구간 {1}개 · 드라이브 순서 어긋남 {2} · 같은 드라이브 안에서 이름순이 아닌 자리 {3} · 이름 CSV 에 없는 줄 {4}{5} (기대: 0 · 0) · 참고: 이름이 '-' · ''' 만 다른 이웃 {6}쌍 (앱 이름 비교가 같은 이름으로 보아 드라이브 · 파일 번호 순으로 놓인다{7})" -f [int]$r[0], $r[1], $r[2], $r[3], $r[4], $(if ($r[5]) { " / 예: " + $r[5] } else { '' }), $r[6], $(if ($r[7]) { ", 예: " + $r[7] } else { '' }))
    }
}
if ((Go) -and (Want 5)) {
    ""
    "[5] 'n' 수정 날짜 정렬: 자동 새로고침해도 같은 날짜끼리 순서가 그대로"
    [void](Round "'n' 수정 날짜 오름차순" $Qn 'Date' $true $true 'hdrstn_probe_Date' { NewProbe 'Date' } 1 $false)
}
if ((Go) -and (Want 6)) {
    ""
    "[6] 'desktop.ini' 이름 정렬: 같은 이름 무리 속에 새 desktop.ini 10개가 끼어 들어와도 기존 줄 순서가 그대로"
    $mk = { for ($i = 1; $i -le 10; $i++) { $d = Join-Path $dir "$i"; [IO.Directory]::CreateDirectory($d) | Out-Null; $f = Join-Path $d 'desktop.ini'; [IO.File]::WriteAllText($f, "[.ShellClassInfo]`r`n"); [IO.File]::SetAttributes($f, [IO.FileAttributes]'Hidden, System') } }
    $hid = $null
    try { $hid = (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json).ShowHiddenSystemItems } catch { }
    "    설정 '숨김 · 시스템 항목 표시' (ShowHiddenSystemItems): $hid"
    if ($hid -ne $true) { Tool "설정에서 '숨김 · 시스템 항목 표시' 가 꺼져 있음 → 앱 설정에서 켜고 -Only 6 으로 다시 실행" }
    else { [void](Round "'desktop.ini' 이름 오름차순" $Qd 'Name' $true $false ($dir + '\') $mk 10 $true) }
}
if ((Go) -and (Want 7)) {
    ""
    "[7] 크기 · 날짜 · 드라이브 · 종류 · 이름 정렬 속도 ('n', 각 3번 Enter, 하단 ms)"
    $Base = @{ Size = '263~348'; Date = '184~252'; Name = '314~346' }
    foreach ($col in 'Size', 'Date', 'Drive', 'Name', 'Kind') {
        if ($col -eq 'Kind') { if (-not (SetSortFile 'Kind' $true)) { if (Go) { Tool "설정 파일로 종류 정렬을 맞추지 못함 (지금 $(GetSort))" }; break } }
        elseif (-not (SetSortTo $col $true)) { Tool "$col 오름차순으로 맞추지 못함"; break }
        $ms = @()
        for ($k = 0; $k -lt 3; $k++) { if (SearchFor $Qn) { $ms += Ms } }
        $med = @($ms | Sort-Object)[1]
        Mark ($ms.Count -eq 3 -and $med -ge 0 -and $med -lt 1000) ("'n' {0:N0}개 · {1} 정렬: {2} ms (중앙 {3}) (기대: 1,000ms 미만{4})" -f (Cnt), $ColK[$col], ($ms -join ' · '), $med, $(if ($Base[$col]) { " · v1.3.5 기준 " + $Base[$col] + "ms" } else { '' }))
    }
}

""
"[정리] 시험 폴더 · CSV 지우기 · 정렬 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
foreach ($f in $csv, $csv2, $csvN, $csvF, (Join-Path $env:TEMP 'hdr_st_a.csv')) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[void][Drv]::Fg($hwnd)
$sp0 = $sort0 -split '/'
if (-not (SetSortTo $sp0[0] ($sp0[1] -eq 'True'))) { [void](SetSortFile $sp0[0] ($sp0[1] -eq 'True')) }
$extra = @(Hist | Where-Object { $newQ -contains $_ })
if ($extra.Count -gt 0) {
    [void][Drv]::SetText(''); [Drv]::Wait(400)
    foreach ($x in $extra) {
        if (-not [Drv]::HistoryOpen($pid0, $hwnd)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(700) }
        $row = $null
        for ($j = 0; $j -lt 10 -and -not $row; $j++) { $row = [Drv]::HistoryRow($pid0, $hwnd, $x); if (-not $row) { [Drv]::Wait(200) } }
        if ($row) { [Drv]::LeftAt([int](($row[8] + $row[10]) / 2), [int](($row[9] + $row[11]) / 2)); [Drv]::Wait(900) }
    }
    [void](CloseHist)
    [Drv]::Park()
}
[void][Drv]::Fg($hwnd)
if ($q0) { if ($h0 -contains $q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) } else { [void][Drv]::SetText($q0) } } else { [void][Drv]::SetText('') }
$h9 = Hist
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and (GetSort) -eq $sort0) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} (처음 {3}) / 시험 폴더 남음 {4} / 검색어 '{5}'" -f $h0.Count, $h9.Count, (GetSort), $sort0, (Test-Path -LiteralPath $dir), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:marks -le 1) { "판정 보류: 항목을 하나도 보지 못함 (-Only '$Only') - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 자동 새로고침 때 크기 · 경로 · 드라이브 · 수정 날짜 · 이름 정렬의 같은 값끼리 순서가 그대로이고, 같은 값은 이름순이며, 정렬 속도가 기준 안이다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
