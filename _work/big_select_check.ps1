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
}
'@

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Threading;
public static class Mx
{
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, int data, UIntPtr e);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    public static void Move(int x, int y) { SetCursorPos(x, y); }
    public static void Down() { mouse_event(2, 0, 0, 0, UIntPtr.Zero); }
    public static void Up() { mouse_event(4, 0, 0, 0, UIntPtr.Zero); }
    public static void Wheel(int d) { mouse_event(0x0800, 0, 0, d, UIntPtr.Zero); }
    public static void ShiftTab() { keybd_event(0x10, 0, 0, UIntPtr.Zero); keybd_event(0x09, 0, 0, UIntPtr.Zero); keybd_event(0x09, 0, 2, UIntPtr.Zero); keybd_event(0x10, 0, 2, UIntPtr.Zero); }
    public static bool Zoomed(IntPtr h) { return IsZoomed(h); }
    public static void Show(IntPtr h, int cmd) { ShowWindow(h, cmd); }
    public static double[] Avg(int x, int y, int w, int h)
    {
        if (w <= 0 || h <= 0) return new double[] { -1, -1, -1, -1 };
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
            double r = 0, gg = 0, b = 0; int n = 0;
            for (int yy = 0; yy < h; yy++) for (int xx = 0; xx < w; xx++) { var c = bmp.GetPixel(xx, yy); r += c.R; gg += c.G; b += c.B; n++; }
            r /= n; gg /= n; b /= n;
            return new double[] { r, gg, b, (r + gg + b) / 3 };
        }
    }
    public static int[] DashBox(int L, int T, int R, int B, int m)
    {
        int x0 = L - m, y0 = T - m, w = R - L + 2 * m, h = B - T + 2 * m;
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x0, y0, 0, 0, new Size(w, h));
            int minx = int.MaxValue, miny = int.MaxValue, maxx = -1, maxy = -1, n = 0;
            for (int y = 0; y < h; y++) for (int x = 0; x < w; x++)
            {
                var c = bmp.GetPixel(x, y);
                if (Math.Abs(c.R - 232) <= 12 && Math.Abs(c.G - 232) <= 12 && Math.Abs(c.B - 236) <= 12)
                {
                    n++; if (x < minx) minx = x; if (y < miny) miny = y; if (x > maxx) maxx = x; if (y > maxy) maxy = y;
                }
            }
            if (n == 0) return new int[] { 0, 0, 0, 0, 0 };
            return new int[] { n, x0 + minx, y0 + miny, x0 + maxx, y0 + maxy };
        }
    }
    static bool Gray(Color c, int lo, int hi)
    {
        int b = (c.R + c.G + c.B) / 3;
        return b >= lo && b <= hi && Math.Abs(c.R - c.G) <= 8 && c.B >= c.R - 2 && c.B - c.R <= 14;
    }
    public static double[] Bar(int L, int T, int R, int B, double s)
    {
        int sw = (int)Math.Ceiling(14 * s), x0 = R - sw, h = B - T;
        var res = new double[15];
        if (sw <= 0 || h <= 0) return res;
        using (var bmp = new Bitmap(sw, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x0, T, 0, 0, new Size(sw, h));
            var cnt = new int[sw];
            for (int x = 0; x < sw; x++)
            {
                int r = 0;
                for (int y = 0; y < h; y++) { if (Gray(bmp.GetPixel(x, y), 59, 165)) { r++; if (r > cnt[x]) cnt[x] = r; } else r = 0; }
            }
            int mx = 0; for (int x = 1; x < sw; x++) if (cnt[x] > cnt[mx]) mx = x;
            res[14] = cnt[mx];
            if (cnt[mx] < 20 * s) return res;
            int cl = mx, cr = mx;
            while (cl > 0 && cnt[cl - 1] >= cnt[mx] * 0.6) cl--;
            while (cr < sw - 1 && cnt[cr + 1] >= cnt[mx] * 0.6) cr++;
            int thL = x0 + cl, thR = x0 + cr + 1;
            int m = (int)Math.Round(2 * s), a = (int)Math.Round(15 * s);
            int barL = thL - m, barR = thR + m, pad = R - barR;
            int barT = T + pad, barB = B - pad, trT = barT + a, trB = barB - a;
            int cx = (cl + cr) / 2, best = 0, bestTop = -1, run = 0, runTop = -1;
            for (int y = Math.Max(0, trT - T - 1); y < Math.Min(h, trB - T + 1); y++)
            {
                if (Gray(bmp.GetPixel(cx, y), 59, 165)) { if (run == 0) runTop = y; run++; if (run > best) { best = run; bestTop = runTop; } }
                else run = 0;
            }
            int[] ink = { int.MaxValue, -1, int.MaxValue, -1 };
            for (int y = Math.Max(0, barT - T); y < Math.Min(h, barB - T); y++)
            {
                int k = y + T < trT ? 0 : (y + T >= trB ? 2 : -1);
                if (k < 0) continue;
                for (int x = cl; x <= cr; x++) if (Gray(bmp.GetPixel(x, y), 59, 255)) { if (y + T < ink[k]) ink[k] = y + T; if (y + T > ink[k + 1]) ink[k + 1] = y + T; }
            }
            res[0] = best > 0 ? 1 : 2;
            res[1] = barL; res[2] = barT; res[3] = barR; res[4] = barB;
            res[5] = thL; res[6] = bestTop + T; res[7] = thR; res[8] = bestTop + T + best;
            res[9] = ink[0]; res[10] = ink[1]; res[11] = ink[2]; res[12] = ink[3];
            res[13] = a;
            return res;
        }
    }
    public static double MaxB(int x, int y, int w, int h)
    {
        if (w <= 0 || h <= 0) return -1;
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
            double mx = 0;
            for (int yy = 0; yy < h; yy++) for (int xx = 0; xx < w; xx++) { var c = bmp.GetPixel(xx, yy); double b = (c.R + c.G + c.B) / 3.0; if (b > mx) mx = b; }
            return mx;
        }
    }
    public static void Save(int x, int y, int w, int h, string path)
    {
        if (w <= 0 || h <= 0) return;
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
            bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        }
    }
}
'@


Add-Type -AssemblyName System.Windows.Forms

$script:fail = 0
$script:tool = 0
$script:abort = $false
function Mark([bool]$ok, [string]$msg) { if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" } }
function Skip([string]$msg) { Write-Host "  [건너뜀] $msg" }
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}' / 초점 '{3}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle(), [Drv]::FocusId())
}

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer_bs_test'
$drop = Join-Path $env:TEMP 'HdrTracer_drop_bs'
$csv = Join-Path $env:TEMP 'hdr_bs_export.csv'
$Mark0 = '__hdr_bigsel_check__'
$pid0 = $p.Id
$NA = 2100
$FB = 1000
$Q = [ordered]@{ All = 'hdrbsq_'; Sub = 'hdrbsq_1'; Inf = '*.inf'; Many = 'n'; Hund = 'thumb*'; Txt = '*.txt'; Multi = '*.dll *.exe *.txt *.log *.png *.jpg *.xml *.json' }
$Hdr = @{ Date = 'HdrDate'; Size = 'HdrSize'; Name = 'HdrName'; Path = 'HdrPath'; Drive = 'HdrDrive' }
$SmoothMs = 300

function Hist {
    for ($i = 0; $i -lt 10; $i++) {
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; $script:histOk = $true; return @($j.SearchHistory | Where-Object { $_ }) } catch { Start-Sleep -Milliseconds 200 }
    }
    $script:histOk = $false
    return @()
}
function GetSort { try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json; return "$($j.SortColumn)/$($j.SortAscending)" } catch { return '?' } }
function SetSortTo([string]$col, [bool]$asc) {
    $want = "$col/$asc"
    for ($i = 0; $i -lt 3 -and (GetSort) -ne $want; $i++) { [void][Drv]::Fg($hwnd); [Drv]::ClickId($Hdr[$col]); [Drv]::Wait(1500) }
    return (GetSort) -eq $want
}
function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '개 선택') { return 0 }; return (Num $t) }
function FmtSize([long]$b) {
    if ($b -lt 1024) { return "$b B" }
    $kb = $b / 1024.0; if ($kb -lt 1024) { return ('{0:0} KB' -f $kb) }
    $mb = $kb / 1024.0; if ($mb -lt 1024) { return ('{0:0.0} MB' -f $mb) }
    return ('{0:0.00} GB' -f ($mb / 1024.0))
}

function Search([string]$q) {
    [void][Drv]::Fg($hwnd)
    if ([Drv]::GetSearch()) { [void][Drv]::SetSearch(''); [Drv]::Wait(800) }
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 30000) { [Drv]::Wait(40); $t = [Drv]::FooterText(); if ($t -ne $prev -and $t -match '개\s*결과') { [Drv]::Wait(700); [Drv]::Init($hwnd); [void][Drv]::ScrollTop(); [Drv]::Wait(400); return $true } }
    return $false
}
function Need([string]$k) {
    if (-not (Search $Q[$k])) { Tool "'$($Q[$k])' 로 검색하지 못함"; return -1 }
    $n = Cnt
    if ($n -le 0) { Tool "'$($Q[$k])' 결과 수를 읽지 못함"; return -1 }
    return $n
}

function ScrollP { try { return ([System.Windows.Automation.ScrollPattern][Drv]::ListEl.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)).Current } catch { return $null } }
function FirstIdx { $s = ScrollP; $n = $script:curN; if (-not $s -or $n -le 0) { return -1 }; $v = $n * $s.VerticalViewSize / 100.0; return [int][math]::Round($s.VerticalScrollPercent * ($n - $v) / 100.0) }

function RectLTRB($l, $t, $r, $b) { return New-Object System.Windows.Rect($l, $t, [math]::Max(0, $r - $l), [math]::Max(0, $b - $t)) }
function SBOf($lr) {
    $res = @{ Ok = $false; Thumb = $null; Why = '' }
    if ($lr.IsEmpty) { $res.Why = '목록 위치를 읽지 못함'; return $res }
    $a = [Mx]::Bar([int]$lr.Left, [int]$lr.Top, [int][math]::Ceiling($lr.Right), [int][math]::Ceiling($lr.Bottom), [Drv]::Scale)
    if ($a[0] -eq 0) { $res.Ok = $true; $res.Why = "손잡이 색이 세로로 이어진 곳이 없음 (가장 긴 곳 {0}px)" -f $a[14]; return $res }
    $res.Bar = RectLTRB $a[1] $a[2] $a[3] $a[4]
    $res.Up = RectLTRB $a[1] $a[2] $a[3] ($a[2] + $a[13])
    $res.Dn = RectLTRB $a[1] ($a[4] - $a[13]) $a[3] $a[4]
    $res.TrackTop = $a[2] + $a[13]; $res.TrackBot = $a[4] - $a[13]
    $w = $a[3] - $a[1]; $wExp = 11 * [Drv]::Scale
    $inkUp = $a[10] -ge 0 -and $a[9] -gt $a[2] -and $a[10] -lt $res.TrackTop - 1
    $inkDn = $a[12] -ge 0 -and $a[11] -gt $res.TrackBot -and $a[12] -lt $a[4] - 1
    $res.Why = "스크롤바 x {0}~{1} (너비 {2}) · y {3}~{4} / 손잡이 y {5}~{6}" -f $a[1], $a[3], $w, $a[2], $a[4], $a[6], $a[8]
    if ([math]::Abs($w - $wExp) -gt 2) { return $res }
    if (-not ($inkUp -and $inkDn)) { return $res }
    if ($a[0] -eq 1) { $res.Thumb = RectLTRB $a[5] $a[6] $a[7] $a[8] }
    $res.Ok = $true
    return $res
}
function SB { return SBOf ([Drv]::RectOf('ResultsList')) }
function SBT([string]$what) { $s = SB; if (-not $s.Thumb) { Tool "스크롤바 손잡이를 찾지 못함 ($what) / $($s.Why)"; return $null }; return $s }
function ParkAway { $r = [Drv]::RectOf('ResultsList'); [Mx]::Move([int]($r.Left + $r.Width * 0.4), [int]($r.Top + $r.Height * 0.5)); [Drv]::Wait(300) }
function Center($r) { return @([int]($r.Left + $r.Width / 2), [int]($r.Top + $r.Height / 2)) }

function SelAll([int]$n) {
    [void][Drv]::Fg($hwnd)
    [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ResetPing()
    $sw = [Diagnostics.Stopwatch]::StartNew()
    [Drv]::Ctrl(0x41)
    while ($sw.ElapsedMilliseconds -lt 8000 -and (SelCount) -ne $n) { [Drv]::Wait(20) }
    $ms = $sw.ElapsedMilliseconds
    [Drv]::Wait(400)
    if ((SelCount) -ne $n) { return -1 }
    return $ms
}
function LitInfo {
    [Drv]::Park(); [Drv]::Wait(400)
    $sv = [Drv]::SelVisible()
    $lit = @([Drv]::Lit())
    return [pscustomobject]@{ Lit = $lit.Count; Exp = [math]::Min([Drv]::SlotCount, $sv[1]); UiaSel = $sv[0]; Vis = $sv[1]; Slots = $lit }
}
function Kept([string]$what, [int]$n) {
    $l = LitInfo
    $c = SelCount
    $note = ''
    $want = $n
    if ($c -ne $n -and $c -gt 0) {
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        $fresh = Cnt
        if ($fresh -eq $c) {
            $note = " · 그사이 다른 프로그램의 파일 변화로 결과가 {0:N0} → {1:N0}개 (Esc 뒤 하단), 전체가 선택돼 있었음" -f $n, $fresh
            $want = $fresh
            if ($n -eq $script:N) { $script:N = $fresh }
        }
        [void](SelAll $c)
    }
    Mark ($c -eq $want -and $l.Lit -ge $l.Exp -and $l.Exp -gt 0) ("{0}: 선택 {1:N0}개 (기대 {2:N0}) · 파란 줄 {3}/{4}{5}" -f $what, $c, $n, $l.Lit, $l.Exp, $note)
}
function HoverColor([int]$k) {
    $y = [int]([Drv]::ListTop + [Drv]::RowH * ($k + 0.5))
    return [Mx]::Avg([int]([Drv]::ListLeft + 3 * [Drv]::Scale), $y - 3, [int](3 * [Drv]::Scale), 7)
}
function RGB($a) { return '({0:N0},{1:N0},{2:N0})' -f $a[0], $a[1], $a[2] }
function Near($a, [int]$r, [int]$g, [int]$b, [int]$tol) { return [math]::Abs($a[0] - $r) -le $tol -and [math]::Abs($a[1] - $g) -le $tol -and [math]::Abs($a[2] - $b) -le $tol }

function DragThumb {
    [void][Drv]::ScrollTop(); [Drv]::Wait(400)
    ParkAway
    $s = SBT '끌기 전'
    if (-not $s) { return $null }
    $c = Center $s.Thumb; $t0 = $s.Thumb.Top; $p0 = (ScrollP).VerticalScrollPercent
    [Drv]::ResetPing()
    [Mx]::Move($c[0], $c[1]); [Drv]::Wait(200); [Mx]::Down(); [Drv]::Wait(150)
    $st = @(); $step = [int](15 * [Drv]::Scale)
    for ($i = 1; $i -le 5; $i++) {
        [Mx]::Move($c[0], $c[1] + $step * $i); [Drv]::Wait(250)
        $ss = SB
        $st += [pscustomobject]@{ D = $step * $i; T = $(if ($ss.Thumb) { [int]($ss.Thumb.Top - $t0) } else { -999 }); P = (ScrollP).VerticalScrollPercent }
    }
    [Mx]::Up(); [Drv]::Wait(400)
    $ping = [Drv]::PingMax
    $follow = @($st | Where-Object { [math]::Abs($_.T - $_.D) -gt 3 }).Count -eq 0
    $mono = $true; $prev = $p0; foreach ($x in $st) { if ($x.P -le $prev) { $mono = $false }; $prev = $x.P }
    [Drv]::Park()
    return [pscustomobject]@{ Ok = ($follow -and $mono); Ping = $ping; Text = ((($st | ForEach-Object { '{0}→{1}' -f $_.D, $_.T }) -join ' / ') + (' · 스크롤 {0:N2}% → {1:N2}% · 응답 최대 {2}ms' -f $p0, $st[-1].P, $ping)) }
}

function Clip {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 8000) { [Drv]::Wait(150); $c = Get-Clipboard -Raw; if ($c -and $c -ne $Mark0) { return $c } }
    return $null
}
function Lines([string]$c) { if (-not $c) { return @() }; return @($c -split "`r?`n" | Where-Object { $_ -ne '' }) }
function CloseMenu { if ([Drv]::FindMenu($pid0, $hwnd)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(300) } }
function NoticeWait {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 12000 -and [Drv]::FooterText() -notmatch '개 선택|개\s*결과') { [Drv]::Wait(100) }
    [Drv]::Wait(300)
}
function Ctx([string]$item) {
    [void][Drv]::Fg($hwnd)
    [Drv]::RightSlot(2)
    $m = [Drv]::WaitMenu($pid0, $hwnd, 2000)
    if (-not $m) { return "행 우클릭에서 메뉴를 잡지 못함" }
    if (-not [Drv]::ClickMenuItem($m, $item)) { CloseMenu; return "메뉴에서 '$item' 을 찾지 못함" }
    return $null
}
function EnsureAll {
    if ((SelCount) -eq $NA) { return $true }
    Write-Host ("    (전체 선택이 아니어서 다시 Ctrl+A: 선택 {0:N0}개)" -f (SelCount))
    return ((SelAll $NA) -ge 0)
}
function TestFiles { return @(Get-ChildItem -LiteralPath $dir -Filter 'hdrbsq_*' -File -ErrorAction SilentlyContinue).Count }
function DeleteDlg([string]$how) {
    $h = [Drv]::WaitConfirm($pid0, $hwnd, 6000)
    if ($h -eq [IntPtr]::Zero) {
        $script:abort = $true
        Tool "$how 뒤 삭제 확인 창을 찾지 못함 (앱의 다른 창: $([Drv]::PopupList($pid0, $hwnd)))"
        return
    }
    $txt = [Drv]::DlgText($h)
    $cancel = [Drv]::CancelConfirm($h, $pid0, $hwnd)
    if (-not $cancel) { $script:abort = $true; Tool "$how 삭제 확인 창의 [취소]를 누르지 못함"; return }
    [Drv]::Wait(500)
    $left = TestFiles
    Mark ($txt -match '(2100|2,100)\s*개' -and $left -eq $NA) ("{0} → 확인 창 '{1}' → [취소] → 시험 파일 {2:N0}개 그대로 (기대: 창에 {3:N0}개, 파일 그대로)" -f $how, $txt, $left, $NA)
}
function OpenDrop([string]$path) {
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $appR = [Drv]::RectOf('ResultsList')
    $w = 520; $hh = 420
    $left = if ($appR.Left - $vs.Left -ge $w + 20) { [int]($appR.Left - $w - 10) } else { [int][math]::Min($vs.Right - $w, $appR.Right + 10) }
    $top = [int][math]::Max($vs.Top, $appR.Top)
    Start-Process explorer.exe -ArgumentList "`"$path`""
    $url = 'file:///' + ($path -replace '\\', '/')
    $sh = New-Object -ComObject Shell.Application
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000) {
        Start-Sleep -Milliseconds 300
        foreach ($win in @($sh.Windows())) {
            try {
                if ($win.LocationURL -and [uri]::UnescapeDataString($win.LocationURL) -ieq $url) {
                    $win.Left = $left; $win.Top = $top; $win.Width = $w; $win.Height = $hh
                    Start-Sleep -Milliseconds 600
                    return @{ Win = $win; X = $left + [int]($w / 2); Y = $top + [int]($hh * 0.6) }
                }
            } catch { }
        }
    }
    return $null
}
function NewFile([string]$name) { $f = Join-Path $dir $name; [IO.File]::WriteAllText($f, 'x'); return $f }
function WaitSelNot([int]$n, [int]$ms) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) { if ((SelCount) -ne $n) { return $sw.ElapsedMilliseconds }; [Drv]::Wait(50) }
    return -1
}
function Go { return ($script:tool -eq 0 -and -not $script:abort) }

">>> 앱을 켜 둔다 (최대화하지 않은 상태). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 7분). 클립보드 내용이 바뀐다. 탐색기 창이 잠깐 뜬다"
">>> $dir 에 1KB 시험 파일 $NA 개를 만들어 전체 대상 기능(복사 · 내보내기 · 끌어 놓기)을 확인한다. 삭제 창은 모두 [취소]로 닫는다"
">>> 검색어: $(($Q.Values | ForEach-Object { "'$_'" }) -join ' · ')"
">>> 끝나면 시험 폴더 · 끌어 놓은 폴더 · 내보낸 파일을 지우고, 기록에 새로 들어간 검색어를 지우고, 정렬 · 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if ([Mx]::Zoomed($hwnd)) { "창이 최대화되어 있음 → 이전 크기로 되돌린 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 12) { "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 → 창을 키우고 다시 실행"; return }
if (-not [Drv]::El('HdrName')) { "헤더를 찾지 못함"; return }
if (-not (Test-Path -LiteralPath 'D:\')) { "D 드라이브가 없음"; return }
$q0 = [Drv]::GetSearch()
$sort0 = GetSort
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$newQ = @($Q.Values | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 정렬 $sort0 / 검색 기록 $($h0.Count)개"

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
$buf = New-Object byte[] $FB
for ($i = 0; $i -lt $buf.Length; $i++) { $buf[$i] = 0x78 }
1..$NA | ForEach-Object { [IO.File]::WriteAllBytes((Join-Path $dir ('hdrbsq_{0:D4}.txt' -f $_)), $buf) }
[Drv]::StartPing($hwnd)
$ok = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 60 -and -not $ok) { if ((Search $Q.All) -and (Cnt) -eq $NA) { $ok = $true } else { [Drv]::Wait(1500) } }
if (-not $ok) { Tool "시험 파일 $NA 개가 60초 안에 검색에 나오지 않음 ($(Cnt)개)" }

if (Go) {
    ""
    "[1] 동작: n 으로 Ctrl+A → 멈춤 없이 전체 강조 · 아래쪽도 강조 · Alt+Tab · 마우스 올림 · Esc"
    $N = Need 'Many'; $script:curN = $N
    if ($N -gt 0) {
        $ms = SelAll $N
        $l = LitInfo
        Mark ($ms -ge 0 -and [Drv]::PingMax -lt $SmoothMs -and [Drv]::PingHung -eq 0 -and $l.Lit -ge $l.Exp) ("Ctrl+A → {0:N0}개 선택까지 {1}ms · 응답 최대 {2}ms · 파란 줄 {3}/{4} (기대: {5}ms 미만 · 보이는 줄 모두 파랑)" -f $N, $ms, [Drv]::PingMax, $l.Lit, $l.Exp, $SmoothMs)
        $parts = @()
        $okAll = $true
        foreach ($pc in 50, 100) { [void][Drv]::ScrollTo($pc); [Drv]::Wait(600); $x = LitInfo; $parts += ('{0}% 위치 {1}/{2}' -f $pc, $x.Lit, $x.Exp); if ($x.Lit -lt $x.Exp -or $x.Exp -le 0) { $okAll = $false } }
        Mark $okAll ("아래로 스크롤해도 강조: {0} (기대: 보이는 줄 모두 파랑)" -f ($parts -join ' · '))
        [void][Drv]::ScrollTop(); [Drv]::Wait(500)
        $ft = [Drv]::FooterText()
        Mark ($ft -match '^[\d,]+개 선택$') ("18만 건 이상 전체 선택 하단: '{0}' (기대: 개수만, 용량 없음)" -f $ft)

        [Drv]::HoverSlot(4)
        $hv = @([Drv]::Lit())
        $hc = HoverColor 4
        Mark (($hv -contains 4) -and (Near $hc 9 71 113 14)) ("전체 선택 중 4번째 줄에 마우스 올림 → 그 줄 색 {0} (기대: 선택 파랑 (9,71,113), 회색으로 안 바뀜)" -f (RGB $hc))

        $o = [Drv]::OpenOther(); [Drv]::Wait(1500)
        $wasOther = [Drv]::IsOther([Drv]::GetForegroundWindow())
        [Drv]::ResetPing()
        [Drv]::AltTab(); [Drv]::Wait(1500)
        $back = [Drv]::GetForegroundWindow() -eq $hwnd
        $pm = [Drv]::PingMax; $ph = [Drv]::PingHung
        if (-not $back) { [void][Drv]::Fg($hwnd); [Drv]::Wait(500) }
        [Drv]::CloseOther(); [Drv]::Wait(500)
        [void][Drv]::Fg($hwnd)
        if (-not $wasOther) { Skip "다른 앱 창이 앞으로 나오지 않아 Alt+Tab 확인을 못 함" }
        else {
            Mark ($back -and $pm -lt $SmoothMs -and $ph -eq 0) ("다른 앱 → Alt+Tab 으로 돌아옴 {0} · 응답 최대 {1}ms (기대: 돌아오고 멈춤 없음)" -f $(if ($back) { '예' } else { '아니오' }), $pm)
            Kept 'Alt+Tab 뒤' $N
        }

        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        [Drv]::HoverSlot(4)
        $hc2 = HoverColor 4
        $c2 = SelCount
        [Drv]::Park()
        Mark ($c2 -eq 0 -and (Near $hc2 45 45 48 8)) ("Esc 뒤 선택 {0}개 · 4번째 줄에 마우스 올림 → 색 {1} (기대: 선택 없음, 회색 (45,45,48))" -f $c2, (RGB $hc2))
    }
}

if (Go) {
    ""
    "[2] 2,000건 이하는 WPF 선택 · 하단 용량 · 일반 선택 · Shift/Ctrl 클릭"
    $n1 = Need 'Sub'; $script:curN = $n1
    if ($n1 -gt 0) {
        $ms = SelAll $n1
        $l = LitInfo
        $ft = [Drv]::FooterText()
        $want = '{0}개 선택, {1}' -f $n1, (FmtSize ([long]$n1 * $FB))
        Mark ($ms -ge 0 -and $l.UiaSel -eq $l.Vis -and $l.Vis -gt 0 -and $l.Lit -ge $l.Exp) ("'{0}' {1:N0}건 Ctrl+A → 목록이 선택으로 아는 줄 {2}/{3} · 파란 줄 {4}/{5} (기대: 기존 WPF 선택이라 보이는 줄이 모두 선택 상태)" -f $Q.Sub, $n1, $l.UiaSel, $l.Vis, $l.Lit, $l.Exp)
        Mark ($ft -eq $want) ("하단 '{0}' (기대: '{1}')" -f $ft, $want)

        [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ClickSlot(3, $true); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ClickSlot(5, $true); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Wait(400)
        $ft = [Drv]::FooterText()
        $want = '3개 선택, {0}' -f (FmtSize (3L * $FB))
        Mark ($ft -eq $want) ("일반 선택 3개(클릭 · Ctrl+클릭 2번) 하단 '{0}' (기대: '{1}')" -f $ft, $want)

        [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ShiftClickSlot(5); [Drv]::Wait([Drv]::ClickGap)
        $l1 = LitInfo; $c1 = SelCount
        [Drv]::ClickSlot(8, $true); [Drv]::Wait([Drv]::ClickGap)
        $l2 = LitInfo; $c2 = SelCount
        $ok1 = $c1 -eq 5 -and (($l1.Slots -join ',') -eq '1,2,3,4,5')
        $ok2 = $c2 -eq 6 -and (($l2.Slots -join ',') -eq '1,2,3,4,5,8')
        Mark ($ok1 -and $ok2) ("1번 줄 클릭 → 5번 줄 Shift+클릭: 선택 {0}개 · 파란 줄 [{1}] / 8번 줄 Ctrl+클릭: 선택 {2}개 · 파란 줄 [{3}] (기대: 5개 [1,2,3,4,5] / 6개 [1,2,3,4,5,8])" -f $c1, ($l1.Slots -join ','), $c2, ($l2.Slots -join ','))
    }
    $cAll = Need 'All'; $script:curN = $cAll
    if ($cAll -eq $NA) {
        $ms = SelAll $NA
        $l = LitInfo
        $ft = [Drv]::FooterText()
        $want = '{0}개 선택, {1}' -f $NA, (FmtSize ([long]$NA * $FB))
        Mark ($ms -ge 0 -and $l.UiaSel -eq 0 -and $l.Lit -ge $l.Exp -and $l.Exp -gt 0) ("'{0}' {1:N0}건 Ctrl+A → 목록이 선택으로 아는 줄 {2}/{3} · 파란 줄 {4}/{5} (기대: 2,000건 초과라 대량 선택 구조, 강조만 파랑)" -f $Q.All, $NA, $l.UiaSel, $l.Vis, $l.Lit, $l.Exp)
        Mark ($ft -eq $want) ("2만 건 이하 전체 선택 하단 '{0}' (기대: '{1}', 1KB 파일 {2:N0}개 합계)" -f $ft, $want, $NA)
        [Drv]::Press(0x1B, $false); [Drv]::Wait(500)
    }
    elseif ($cAll -gt 0) { Tool "'$($Q.All)' 결과가 $cAll 개 (기대 $NA)" }
}

if (Go) {
    ""
    "[3] *.inf 전체 선택 → 개수와 실제 용량 · 걸림 없음"
    $ni = Need 'Inf'; $script:curN = $ni
    if ($ni -gt 0) {
        $ms = SelAll $ni
        $pm = [Drv]::PingMax
        $ft = [Drv]::FooterText()
        $okT = $ft -match ('^{0}개 선택, (.+)$' -f $ni) -and $Matches[1] -ne '0 B'
        Mark ($ms -ge 0 -and $okT) ("'{0}' {1:N0}건 Ctrl+A → 하단 '{2}' (기대: '{1}개 선택, 용량' 이고 0 B 가 아님)" -f $Q.Inf, $ni, $ft)
        Mark ($ms -ge 0 -and $pm -lt $SmoothMs -and [Drv]::PingHung -eq 0) ("그때 하단 표시까지 {0}ms · 응답 최대 {1}ms (기대: {2}ms 미만)" -f $ms, $pm, $SmoothMs)

        "    정렬 헤더 클릭 (같은 결과, 순서만 바뀜)"
        $before = GetSort
        $col = if ($before -like 'Name/*') { 'Size' } else { 'Name' }
        [Drv]::ResetPing()
        [Drv]::ClickId($Hdr[$col]); [Drv]::Wait(2000)
        $after = GetSort
        if ($after -eq $before) { Tool "'$col' 헤더를 눌러도 정렬이 바뀌지 않음 ($before)" }
        else { Kept ("정렬 {0} → {1} 뒤" -f $before, $after) $ni }
        $sp0 = $before -split '/'
        if (-not (SetSortTo $sp0[0] ($sp0[1] -eq 'True'))) { Tool "정렬을 $before 로 되돌리지 못함 (지금 $(GetSort))" }
        [Drv]::Wait(800)

        "    *.inf 처럼 적은 결과에서 손잡이 끌기"
        if ((SelCount) -ne $ni) { [void](SelAll $ni) }
        $d = DragThumb
        if ($d) { Mark ($d.Ok -and $d.Ping -lt $SmoothMs) ("Ctrl+A 후 손잡이 끌기: {0} (기대: 마우스만큼 따라오고 스크롤이 늘어남)" -f $d.Text); Kept 'Ctrl+A 후 손잡이 끌기 뒤' $ni }
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        [Drv]::ClickSlot(2, $false); [Drv]::Wait([Drv]::ClickGap)
        $d = DragThumb
        if ($d) { Mark ($d.Ok -and $d.Ping -lt $SmoothMs -and (SelCount) -eq 1) ("항목 하나 선택 후 손잡이 끌기: {0} · 선택 {1}개 (기대: 끌기가 시작되지 않고 스크롤됨, 선택 1개)" -f $d.Text, (SelCount)) }
        [void][Drv]::ScrollTop()
    }
}

if (Go) {
    ""
    "[4] 전체 선택 유지: 휠 · 손잡이 끌기 · ▼ 클릭 · 빈 트랙 클릭 · ▼ 누르고 있기 · 자동 재검색 · 항목 선택 후 끌기 ('n')"
    $N = Need 'Many'; $script:curN = $N
    if ($N -gt 0) {
        [void](SelAll $N)
        [Drv]::ParkFar()
        for ($i = 0; $i -lt 10; $i++) { [Mx]::Wheel(-120); [Drv]::Wait(80) }
        [Drv]::Wait(500)
        Kept '휠 10칸 뒤' $N
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        $d = DragThumb
        if ($d) { Mark ($d.Ok -and $d.Ping -lt $SmoothMs) ("Ctrl+A 후 손잡이 끌기: {0}" -f $d.Text); Kept '손잡이 끌기 뒤' $N }
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        $s = SBT '▼ 클릭 전'
        if ($s) {
            $f0 = FirstIdx
            $c = Center $s.Dn
            [Mx]::Move($c[0], $c[1]); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(60); [Mx]::Up(); [Drv]::Wait(500)
            $f1 = FirstIdx
            Kept ("▼ 한 번 클릭 (맨 위 행 {0} → {1}) 뒤" -f $f0, $f1) $N
            $s = SBT '트랙 클릭 전'
            if ($s) {
                $x = [int]($s.Bar.Left + $s.Bar.Width / 2); $y = [int]($s.Thumb.Bottom + 30 * [Drv]::Scale)
                [Mx]::Move($x, $y); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(60); [Mx]::Up(); [Drv]::Wait(500)
                $f2 = FirstIdx
                Kept ("빈 트랙 클릭 (맨 위 행 {0} → {1}) 뒤" -f $f1, $f2) $N
                [Mx]::Move($c[0], $c[1]); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(2000); [Mx]::Up(); [Drv]::Wait(500)
                $f3 = FirstIdx
                Kept ("▼ 2초 누르고 있기 (맨 위 행 {0} → {1}) 뒤" -f $f2, $f3) $N
            }
        }
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)

        "    한동안 두기: 배경에서 파일이 생기고 지워져 자동 재검색이 돌아도 유지"
        $f = NewFile 'hdrbsnew_idle.txt'
        $t1 = WaitSelNot $N 8000
        $c1 = SelCount
        Remove-Item -LiteralPath $f -Force
        $t2 = WaitSelNot $c1 8000
        [Drv]::Wait(800)
        Mark ($t1 -ge 0 -and $c1 -eq $N + 1) ("'n' 에 걸리는 파일 생성 → {0}ms 뒤 선택 {1:N0}개 (기대: 결과가 늘어난 {2:N0}개 모두 선택)" -f $t1, $c1, ($N + 1))
        Kept ("그 파일 삭제 → {0}ms 뒤" -f $t2) $N

        "    항목 하나 선택 후 손잡이 끌기"
        [Drv]::ClickSlot(2, $false); [Drv]::Wait([Drv]::ClickGap)
        $d = DragThumb
        if ($d) { Mark ($d.Ok -and $d.Ping -lt $SmoothMs -and (SelCount) -eq 1) ("항목 하나 선택 후 손잡이 끌기: {0} · 선택 {1}개 (기대: 끌기가 시작되지 않고 스크롤됨, 선택 1개)" -f $d.Text, (SelCount)) }
        [void][Drv]::ScrollTop()
    }
}

if (Go) {
    ""
    "[5] 스크롤하는 동안 자동 재검색을 미루고, 멈추면 1초쯤 뒤 갱신 ('*.txt' 전체 선택 중)"
    $nt = Need 'Txt'; $script:curN = $nt
    if ($nt -gt 0) {
        [void](SelAll $nt)
        $n0 = SelCount
        [void][Drv]::ScrollTo(50); [Drv]::Wait(500)
        [Drv]::ParkFar()
        $f = $null; $log = @(); $tc = -1
        $sw = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt 40; $i++) {
            $dlt = if ([math]::Floor($i / 4) % 2 -eq 0) { -120 } else { 120 }
            [Mx]::Wheel($dlt); [Drv]::Wait(220)
            if ($i -eq 6) { $f = NewFile 'hdrbsnew_scroll.txt'; $tc = $sw.ElapsedMilliseconds }
            if ($i -gt 6) { $log += SelCount }
        }
        $scrollEnd = $sw.ElapsedMilliseconds
        [Drv]::Park()
        $t = WaitSelNot $n0 6000
        $c9 = SelCount
        $moved = @($log | Where-Object { $_ -ne $n0 }).Count
        Mark ($moved -eq 0) ("파일 생성 뒤 {0:N1}초 동안 계속 스크롤: 그동안 선택 수가 바뀐 횟수 {1} / {2} (기대: 0, 목록을 갈아끼우지 않음)" -f (($scrollEnd - $tc) / 1000.0), $moved, $log.Count)
        Mark ($t -ge 0 -and $t -le 3000 -and $c9 -gt $n0) ("스크롤을 멈추고 {0}ms 뒤 갱신 → 선택 {1:N0} → {2:N0}개 (기대: 3초 안에 새 파일이 들어와 늘어나고 전체 선택 유지)" -f $t, $n0, $c9)
        if ($f) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
        [Drv]::Wait(1500)
        [void][Drv]::ScrollTop()
    }
}

if (Go) {
    ""
    "[6] 전체 선택이 풀려야 하는 경우: Esc · 항목 클릭 · 새 검색어 ('$($Q.All)' $NA 건)"
    $cAll = Need 'All'; $script:curN = $cAll
    if ($cAll -eq $NA) {
        [void](SelAll $NA); [Drv]::Press(0x1B, $false); [Drv]::Wait(600)
        $l = LitInfo
        Mark ((SelCount) -eq 0 -and $l.Lit -eq 0) ("Esc → 선택 {0}개 · 파란 줄 {1} (기대: 0 · 0)" -f (SelCount), $l.Lit)
        [void](SelAll $NA); [Drv]::ClickSlot(3, $false); [Drv]::Wait([Drv]::ClickGap)
        $l = LitInfo
        Mark ((SelCount) -eq 1 -and (($l.Slots -join ',') -eq '3')) ("항목 클릭 → 선택 {0}개 · 파란 줄 [{1}] (기대: 1개 [3])" -f (SelCount), ($l.Slots -join ','))
        [void](SelAll $NA)
        if (Search $Q.Sub) {
            $l = LitInfo
            Mark ((SelCount) -eq 0 -and $l.Lit -eq 0 -and (Cnt) -gt 0) ("새 검색어 '{0}' → 하단 '{1}' · 파란 줄 {2} (기대: 선택 없음)" -f $Q.Sub, [Drv]::FooterText(), $l.Lit)
        }
        else { Tool "'$($Q.Sub)' 로 검색하지 못함" }
    }
    elseif ($cAll -gt 0) { Tool "'$($Q.All)' 결과가 $cAll 개 (기대 $NA)" }
}

if (Go) {
    ""
    "[7] 기능이 전체를 대상으로 동작 ('$($Q.All)' $NA 건 Ctrl+A)"
    $cAll = Need 'All'; $script:curN = $cAll
    if ($cAll -ne $NA) { Tool "'$($Q.All)' 결과가 $cAll 개 (기대 $NA)" }
    elseif ((SelAll $NA) -lt 0) { Tool "Ctrl+A 로 $NA 개가 선택되지 않음 ($(SelCount))" }
    else {
        $pathRx = '^' + [regex]::Escape($dir) + '\\hdrbsq_\d{4}\.txt$'
        Set-Clipboard -Value $Mark0
        $e = Ctx '경로 복사'
        if ($e) { Tool $e } else {
            $l1 = Lines (Clip)
            $bad = @($l1 | Where-Object { $_ -notmatch $pathRx }).Count
            Mark ($l1.Count -eq $NA -and $bad -eq 0) ("우클릭 → 경로 복사 → {0:N0}줄 · 전체 경로가 아닌 줄 {1} (기대: {2:N0}줄 · 0)" -f $l1.Count, $bad, $NA)
            NoticeWait
        }
        if ((Go) -and (EnsureAll)) {
            Set-Clipboard -Value $Mark0
            [void][Drv]::Fg($hwnd)
            [Drv]::CtrlShift(0x43)
            $l2 = Lines (Clip)
            $bad = @($l2 | Where-Object { $_ -notmatch $pathRx }).Count
            Mark ($l2.Count -eq $NA -and $bad -eq 0) ("Ctrl+Shift+C → {0:N0}줄 · 전체 경로가 아닌 줄 {1} (기대: {2:N0}줄 · 0)" -f $l2.Count, $bad, $NA)
            NoticeWait
        }
        if ((Go) -and (EnsureAll)) {
            Set-Clipboard -Value $Mark0
            $e = Ctx '이름 복사'
            if ($e) { Tool $e } else {
                $l3 = Lines (Clip)
                $bad = @($l3 | Where-Object { $_ -notmatch '^hdrbsq_\d{4}\.txt$' }).Count
                $uniq = @($l3 | Sort-Object -Unique).Count
                Mark ($l3.Count -eq $NA -and $bad -eq 0 -and $uniq -eq $NA) ("우클릭 → 이름 복사 → {0:N0}줄 · 이름이 아닌 줄 {1} · 서로 다른 이름 {2:N0} (기대: {3:N0} · 0 · {3:N0})" -f $l3.Count, $bad, $uniq, $NA)
                NoticeWait
            }
        }
        if ((Go) -and (EnsureAll)) {
            Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
            $e = Ctx '선택 항목 내보내기'
            if ($e) { Tool $e } else {
                $dlg = [Drv]::WaitDialog($pid0, 5000)
                if (-not $dlg) { Tool '저장 창이 뜨지 않음' }
                else {
                    Set-Clipboard -Value $csv
                    $err = [Drv]::SaveAs($dlg, $csv)
                    if ($err) { Tool "저장 창: $err"; [void][Drv]::CloseDialogs($pid0) }
                    else {
                        $sw = [Diagnostics.Stopwatch]::StartNew()
                        while ($sw.ElapsedMilliseconds -lt 10000 -and -not (Test-Path -LiteralPath $csv)) { [Drv]::Wait(100) }
                        [Drv]::Wait(800)
                        $rows = @()
                        if (Test-Path -LiteralPath $csv) { $rows = @(Get-Content -LiteralPath $csv -Encoding UTF8 | Where-Object { $_ -ne '' } | Select-Object -Skip 1) }
                        $hit = @($rows | Where-Object { $_ -match 'hdrbsq_\d{4}\.txt' }).Count
                        Mark ($rows.Count -eq $NA -and $hit -eq $NA) ("우클릭 → 선택 항목 내보내기 → 저장된 행 {0:N0}개 · 시험 파일 행 {1:N0} (기대: {2:N0} · {2:N0})" -f $rows.Count, $hit, $NA)
                    }
                }
                NoticeWait
            }
        }
        if ((Go) -and (EnsureAll)) {
            $e = Ctx '휴지통으로 삭제'
            if ($e) { Tool $e } else { DeleteDlg '우클릭 → 휴지통으로 삭제' }
        }
        if ((Go) -and (EnsureAll)) {
            [void][Drv]::Fg($hwnd)
            [Drv]::Press(0x2E, $false)
            DeleteDlg 'Del 키'
        }
        if ((Go) -and (EnsureAll)) {
            $dw = OpenDrop $drop
            if (-not $dw) { Tool '끌어 놓을 탐색기 창을 열지 못함' }
            else {
                [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
                if ((SelCount) -ne $NA) { [void](SelAll $NA) }
                [Drv]::Drag(2, $dw.X, $dw.Y)
                $sw = [Diagnostics.Stopwatch]::StartNew(); $cp = 0; $last = -1; $stable = 0
                while ($sw.ElapsedMilliseconds -lt 120000 -and $stable -lt 4) {
                    Start-Sleep -Milliseconds 1000
                    $cp = @(Get-ChildItem -LiteralPath $drop -File -ErrorAction SilentlyContinue).Count
                    if ($cp -eq $last -and $cp -gt 0) { $stable++ } else { $stable = 0 }
                    $last = $cp
                }
                Mark ($cp -eq $NA) ("탐색기로 끌어 놓기 → 복사된 파일 {0:N0}개 (기대: {1:N0}개)" -f $cp, $NA)
                try { $dw.Win.Quit() } catch { }
                Start-Sleep -Milliseconds 1000
                Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
                [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
            }
        }
    }
}

if (Go) {
    ""
    "[8] 일반 선택 회귀: 100건 선택 유지 · 2,000개 넘는 Shift 범위 · 자동 재검색 중 응답 · 최소화/최대화/복원"
    $nh = Need 'Hund'; $script:curN = $nh
    if ($nh -ge 100) {
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        $stuck = -1
        for ($i = 1; $i -le 99; $i++) {
            [Drv]::Press(0x28, $true)
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 1500 -and (SelCount) -ne $i + 1) { [Drv]::Wait(20) }
            if ((SelCount) -ne $i + 1) { $stuck = $i; break }
        }
        [Drv]::Wait(800)
        $c0 = SelCount
        if ($c0 -ne 100) { Mark $false ("Shift+↓ 를 한 번씩 눌러 100개 선택: {0}번째 누름에서 선택 {1}개 (기대: 누를 때마다 1개씩 늘어남)" -f $stuck, $c0) }
        else {
            $tt = @()
            for ($k = 1; $k -le 3; $k++) {
                $f = NewFile ("hdrbsnew_keep{0}.txt" -f $k)
                [Drv]::Wait(10000)
                Remove-Item -LiteralPath $f -Force
                [Drv]::Wait(5000)
                $tt += SelCount
            }
            Mark (@($tt | Where-Object { $_ -ne 100 }).Count -eq 0) ("'{0}' 100건 선택 → 약 45초 동안 배경 파일 변경 6번(자동 재검색) → 선택 {1} (기대: 매번 100)" -f $Q.Hund, ($tt -join ' / '))
        }
    }
    elseif ($nh -gt 0) { Skip "'$($Q.Hund)' 결과가 $nh 개라 100건 선택을 못 함" }

    $N = Need 'Many'; $script:curN = $N
    if ($N -gt 0) {
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ResetPing()
        $sw = [Diagnostics.Stopwatch]::StartNew(); [Drv]::Press(0x23, $true)
        while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -le 2000) { [Drv]::Wait(20) }
        $tE = $sw.ElapsedMilliseconds; [Drv]::Wait(300); $cE = SelCount
        $sw = [Diagnostics.Stopwatch]::StartNew(); [Drv]::Press(0x21, $true)
        while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -eq $cE) { [Drv]::Wait(20) }
        $tU = $sw.ElapsedMilliseconds; [Drv]::Wait(300); $cU = SelCount
        $sw = [Diagnostics.Stopwatch]::StartNew(); [Drv]::Press(0x22, $true)
        while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -eq $cU) { [Drv]::Wait(20) }
        $tD = $sw.ElapsedMilliseconds; [Drv]::Wait(300); $cD = SelCount
        $pm = [Drv]::PingMax
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        $nNow = Cnt
        $note = if ($nNow -ne $N) { " · 그사이 다른 프로그램의 파일 변화로 결과가 {0:N0} → {1:N0}개" -f $N, $nNow } else { '' }
        Mark ($cE -eq $nNow -and $tE -lt 1000 -and $cU -gt 2000 -and $cU -lt $cE -and $tU -lt 1000 -and $cD -eq $cE -and $tD -lt 1000) ("맨 위 클릭 → Shift+End {0:N0}개 {1}ms · Shift+PageUp {2:N0}개 {3}ms · Shift+PageDown {4:N0}개 {5}ms · 응답 최대 {6}ms{7} (기대: 각각 1초 안, 전체 {8:N0} → 한 페이지 적게 → 전체)" -f $cE, $tE, $cU, $tU, $cD, $tD, $pm, $note, $nNow)

        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        [void][Drv]::ScrollTo(50); [Drv]::Wait(700)
        $fi = FirstIdx
        $sw = [Diagnostics.Stopwatch]::StartNew(); [Drv]::ShiftClickSlot(3)
        while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -le 1) { [Drv]::Wait(20) }
        $tS = $sw.ElapsedMilliseconds; $cS = SelCount
        $expS = $fi + 4
        Mark ([math]::Abs($cS - $expS) -le 2 -and $cS -gt 2000 -and $tS -lt 1000) ("맨 위 클릭 → 50% 위치의 4번째 줄 Shift+클릭 → {0:N0}개 {1}ms (기대: 약 {2:N0}개, 1초 안)" -f $cS, $tS, $expS)

        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Press(0x23, $true)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -ne $N) { [Drv]::Wait(20) }
        [Drv]::ResetPing()
        $f = NewFile 'hdrbsnew_auto.txt'
        [Drv]::Wait(6000)
        $pm = [Drv]::PingMax; $ph = [Drv]::PingHung; $cA = SelCount
        Remove-Item -LiteralPath $f -Force
        [Drv]::Wait(3000)
        Mark ($pm -lt 1000 -and $ph -eq 0 -and $cA -ge $N) ("맨 위 클릭 → Shift+End → 'n' 에 걸리는 파일 생성(자동 재검색) 6초 → 응답 최대 {0}ms · 응답 없음 {1}번 · 선택 {2:N0}개 (기대: 1초 미만 · 0번 · 선택 유지)" -f $pm, $ph, $cA)

        $c0 = SelCount
        $r = @()
        [void][Drv]::Minimize($hwnd); [Drv]::Wait(1000); [void][Drv]::Fg($hwnd); [Drv]::Wait(1000); $r += SelCount
        [Mx]::Show($hwnd, 3); [Drv]::Wait(1500); $r += SelCount
        [Mx]::Show($hwnd, 9); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd); $r += SelCount
        Mark (@($r | Where-Object { $_ -ne $c0 }).Count -eq 0 -and $c0 -gt 2000) ("Shift+End 선택 {0:N0}개 → 최소화 · 복원 {1:N0} / 최대화 {2:N0} / 이전 크기 {3:N0} (기대: 모두 같다)" -f $c0, $r[0], $r[1], $r[2])
        [void][Drv]::ScrollTop(); [Drv]::Wait(300)
        [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ClickSlot(3, $true); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ClickSlot(5, $true); [Drv]::Wait([Drv]::ClickGap)
        $r = @()
        [void][Drv]::Minimize($hwnd); [Drv]::Wait(1000); [void][Drv]::Fg($hwnd); [Drv]::Wait(1000); $r += SelCount
        [Mx]::Show($hwnd, 3); [Drv]::Wait(1500); $r += SelCount
        [Mx]::Show($hwnd, 9); [Drv]::Wait(1500); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd); $l = LitInfo; $r += SelCount
        Mark (@($r | Where-Object { $_ -ne 3 }).Count -eq 0 -and (($l.Slots -join ',') -eq '1,3,5')) ("Ctrl 로 3개 선택 → 최소화 · 복원 {0} / 최대화 {1} / 이전 크기 {2} · 파란 줄 [{3}] (기대: 3 · 3 · 3 · [1,3,5])" -f $r[0], $r[1], $r[2], ($l.Slots -join ','))
    }

    foreach ($k in 'Multi', 'Many') {
        $nm = Need $k; $script:curN = $nm
        if ($nm -le 0) { continue }
        [void](SelAll $nm)
        [Drv]::ParkFar(); [Drv]::ResetPing()
        for ($i = 0; $i -lt 30; $i++) { [Mx]::Wheel(-120); [Drv]::Wait(60) }
        [Drv]::Wait(400); $p1 = [Drv]::PingMax; $k1 = SelCount
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        [Drv]::ClickSlot(3, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ParkFar(); [Drv]::ResetPing()
        for ($i = 0; $i -lt 30; $i++) { [Mx]::Wheel(-120); [Drv]::Wait(60) }
        [Drv]::Wait(400); $p2 = [Drv]::PingMax; $k2 = SelCount
        [Drv]::Park()
        Mark ($p1 -lt $SmoothMs -and $p2 -lt $SmoothMs -and $k1 -eq $nm -and $k2 -eq 1) ("'{0}' {1:N0}건: Ctrl+A → 휠 30칸 응답 최대 {2}ms (선택 {3:N0}) · 항목 하나 선택 → 휠 30칸 응답 최대 {4}ms (선택 {5}) (기대: {6}ms 미만, 선택 유지)" -f $Q[$k], $nm, $p1, $k1, $p2, $k2, $SmoothMs)
        [void][Drv]::ScrollTop()
    }
}

if (Go) {
    ""
    "[9] 결과가 없어지면 전체 선택이 풀린다 ('$($Q.All)' 전체 선택 중 시험 파일을 모두 지움)"
    $cAll = Need 'All'; $script:curN = $cAll
    if ($cAll -eq $NA -and (SelAll $NA) -ge 0) {
        Get-ChildItem -LiteralPath $dir -Filter 'hdrbsq_*' -File | Remove-Item -Force
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 30000 -and (SelCount) -ne 0) { [Drv]::Wait(200) }
        $ft0 = [Drv]::FooterText()
        1..3 | ForEach-Object { [void](NewFile ('hdrbsq_r{0}.txt' -f $_)) }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 15000 -and (Cnt) -ne 3) { [Drv]::Wait(200) }
        $l = LitInfo
        Mark ((Cnt) -eq 3 -and $l.Lit -eq 0 -and (SelCount) -eq 0) ("파일을 모두 지운 뒤 하단 '{0}' → 새 파일 3개가 들어온 뒤 하단 '{1}' · 파란 줄 {2} (기대: 선택 없음, 새 줄은 강조되지 않음)" -f $ft0, [Drv]::FooterText(), $l.Lit)
    }
    else { Tool "'$($Q.All)' 전체 선택을 만들지 못함 ($cAll 개)" }
}

""
if ($script:abort) {
    "[중단] 삭제 확인 창 처리에 실패해 여기서 멈춘다. 앱에 삭제 창이 떠 있으면 반드시 [취소]를 누른다"
    "       그 뒤 시험 폴더 $dir 와 $drop 를 직접 지우고, 검색 기록에 새로 들어간 검색어를 지운다"
    [Drv]::StopPing()
    return
}
"[정리] 시험 폴더 · 끌어 놓은 폴더 · 내보낸 파일 지우기 · 창 크기 · 정렬 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
[Mx]::Up()
[Drv]::CloseOther()
CloseMenu
if ([Mx]::Zoomed($hwnd)) { [Mx]::Show($hwnd, 9); [Drv]::Wait(1000) }
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
[void][Drv]::Fg($hwnd)
if ((SelCount) -gt 0) { [Drv]::Press(0x1B, $false); [Drv]::Wait(500) }
if ($sort0 -ne '?' -and (GetSort) -ne $sort0) { $sp0 = $sort0 -split '/'; [void](SetSortTo $sp0[0] ($sp0[1] -eq 'True')) }
$extra = @(Hist | Where-Object { $newQ -contains $_ })
if ($extra.Count -gt 0) {
    [void][Drv]::Fg($hwnd)
    [void][Drv]::SetText(''); [Drv]::Wait(400)
    foreach ($x in $extra) {
        if (-not [Drv]::HistoryOpen($pid0, $hwnd)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(700) }
        $row = $null
        for ($j = 0; $j -lt 10 -and -not $row; $j++) { $row = [Drv]::HistoryRow($pid0, $hwnd, $x); if (-not $row) { [Drv]::Wait(200) } }
        if ($row) { [Drv]::LeftAt([int](($row[8] + $row[10]) / 2), [int](($row[9] + $row[11]) / 2)); [Drv]::Wait(900) }
    }
    if ([Drv]::HistoryOpen($pid0, $hwnd)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(300) }
    [Drv]::Park()
}
[void][Drv]::Fg($hwnd)
if ($q0) { if ($h0 -contains $q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) } else { [void][Drv]::SetText($q0) } } else { [void][Drv]::SetText('') }
[Drv]::StopPing()
try { [System.Windows.Forms.Clipboard]::Clear() } catch { }
$h9 = Hist
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and (GetSort) -eq $sort0) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} (처음 {3}) / 시험 폴더 남음 {4} / 최대화 {5} / 검색어 '{6}'" -f $h0.Count, $h9.Count, (GetSort), $sort0, (Test-Path -LiteralPath $dir), [Mx]::Zoomed($hwnd), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 대량 선택의 강조 · 하단 용량 · 유지 · 해제 · 전체 대상 기능 · 일반 선택 회귀가 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
