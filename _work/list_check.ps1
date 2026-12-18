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
    public static void Move(int x, int y) { SetCursorPos(x, y); }
    public static void Drag(int x0, int y0, int x1, int y1)
    {
        SetCursorPos(x0, y0); Thread.Sleep(100);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(100);
        for (int s = 1; s <= 20; s++) { SetCursorPos(x0 + (x1 - x0) * s / 20, y0 + (y1 - y0) * s / 20); Thread.Sleep(25); }
        Thread.Sleep(200);
        mouse_event(4, 0, 0, 0, UIntPtr.Zero); Thread.Sleep(300);
    }
    public static void Wheel(int d) { mouse_event(0x0800, 0, 0, d, UIntPtr.Zero); }
    public static void Dbl(int x, int y)
    {
        SetCursorPos(x, y); Thread.Sleep(60);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(70);
        mouse_event(2, 0, 0, 0, UIntPtr.Zero); mouse_event(4, 0, 0, 0, UIntPtr.Zero);
    }
    public static double[] Line(int x, int y0, int y1)
    {
        int w = 33, h = y1 - y0;
        if (h <= 2) return new double[] { -1, 0 };
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x - 16, y0, 0, 0, new Size(w, h));
            double best = 0; int bo = 0;
            for (int c = 3; c <= 29; c++)
            {
                int hit = 0;
                for (int y = 0; y < h; y++)
                {
                    Func<int, double> B = (xx) => { var p = bmp.GetPixel(xx, y); return (p.R + p.G + p.B) / 3.0; };
                    double side = (B(c - 3) + B(c + 3)) / 2.0;
                    if (Math.Abs(B(c) - side) >= 10 && Math.Abs(B(c - 3) - B(c + 3)) < 10) hit++;
                }
                double f = (double)hit / h;
                if (f > best) { best = f; bo = c - 16; }
            }
            return new double[] { best, bo };
        }
    }
    public static void Save(int x, int y, int w, int h, string path)
    {
        using (var bmp = new Bitmap(w, h))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, h));
            bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        }
    }
}
'@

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

$exe = $null
try { $exe = $p.MainModule.FileName } catch { }
if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer_list_test'
$drop = Join-Path $env:TEMP 'HdrTracer_drop_list'
$tok = 'hdrtlst'
$script:h = $hwnd
$script:pidNow = $p.Id
$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$CT = [System.Windows.Automation.ControlType]
function Cond($prop, $val) { return New-Object System.Windows.Automation.PropertyCondition($prop, $val) }

function Cfg { try { return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null } }
function Hist { $j = Cfg; if ($j) { return @($j.SearchHistory) } else { return @() } }
function Pins { $j = Cfg; if ($j) { return @($j.PinnedSearches) } else { return @() } }
function GetSort { $j = Cfg; if ($j) { return "$($j.SortColumn)/$($j.SortAscending)" } else { return '?' } }
function Procs { return @(Get-Process HdrTracer -ErrorAction SilentlyContinue) }
function Wins { return @(Procs | Where-Object { $_.MainWindowHandle -ne 0 -and [Drv]::Vis($_.MainWindowHandle) }) }
function Num([string]$t) { $m = [regex]::Match("$t", '\d{1,3}(,\d{3})+|\d+'); if ($m.Success) { return [long]($m.Value -replace ',', '') } else { return -1 } }
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function SelCount { $t = [Drv]::FooterText(); if ($t -match '선택') { return (Num $t) } else { return 0 } }
function FmtSize([long]$b) {
    if ($b -lt 1024) { return "$b B" }
    $kb = $b / 1024.0; if ($kb -lt 1024) { return ('{0:0} KB' -f $kb) }
    $mb = $kb / 1024.0; if ($mb -lt 1024) { return ('{0:0.0} MB' -f $mb) }
    return ('{0:0.00} GB' -f ($mb / 1024.0))
}

function Attach([IntPtr]$hw) {
    $script:h = $hw
    [Drv]::SetMain($hw)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { [Drv]::Init($hw); if ([Drv]::SearchEl -and [Drv]::Footer -and [Drv]::ListEl) { return $true }; Start-Sleep -Milliseconds 50 } while ($sw.ElapsedMilliseconds -lt 10000)
    return $false
}

function CloseHist {
    for ($i = 0; $i -lt 5; $i++) {
        if (-not [Drv]::HistoryOpen($script:pidNow, $script:h)) { return $true }
        if ($i -lt 2) { [Drv]::Press(0x1B, $false) } else { [Drv]::ClickId('FooterText') }
        [Drv]::Wait(400)
    }
    return (-not [Drv]::HistoryOpen($script:pidNow, $script:h))
}

function SetSortTo([string]$col, [bool]$asc) {
    $want = "$col/$asc"
    for ($i = 0; $i -lt 3 -and (GetSort) -ne $want; $i++) {
        [void][Drv]::Fg($script:h)
        if (-not (CloseHist)) { Tool "검색 기록 팝업이 닫히지 않아 '$col' 헤더를 누르지 않음 (팝업이 헤더를 덮어 기록을 지울 수 있다)"; return $false }
        [Drv]::ClickId("Hdr$col"); [Drv]::Wait(1500)
    }
    return (GetSort) -eq $want
}

function Search([string]$q) {
    [void][Drv]::Fg($script:h)
    if ([Drv]::FooterText() -match '개\s*결과|선택') { [void][Drv]::SetSearch(''); [Drv]::Wait(700) }
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000) {
        [Drv]::Wait(40)
        $t = [Drv]::FooterText()
        if ($t -ne $prev -and $t -match '개\s*결과') { [Drv]::Wait(600); [void][Drv]::ScrollTop(); [Drv]::Wait(300); return $true }
    }
    return $false
}

function Cells {
    $hdr = [ordered]@{}
    foreach ($c in 'Drive', 'Name', 'Path', 'Size', 'Date') { $hdr[$c] = [Drv]::RectOf("Hdr$c") }
    $rows = @()
    try { $items = [Drv]::ListEl.FindAll($TS::Children, (Cond $AE::ControlTypeProperty $CT::ListItem)) } catch { return @() }
    foreach ($it in $items) {
        try {
            $r = $it.Current.BoundingRectangle
            if ($r.IsEmpty) { continue }
            $row = [ordered]@{ Top = $r.Top; Bottom = $r.Bottom }
            $texts = @($it.FindAll($TS::Descendants, (Cond $AE::ControlTypeProperty $CT::Text)))
            $keys = @($hdr.Keys)
            for ($ti = 0; $ti -lt $texts.Count; $ti++) {
                $t = $texts[$ti]
                $tr = $t.Current.BoundingRectangle
                $col = $null
                if ($texts.Count -eq $keys.Count) { $col = $keys[$ti] }
                elseif (-not $tr.IsEmpty) {
                    foreach ($k2 in $keys) { $hr = $hdr[$k2]; if (-not $hr.IsEmpty -and $hr.Left -le $tr.Left + 12) { $col = $k2 } }
                }
                if (-not $col -or $row.Contains($col)) { continue }
                $hr = $hdr[$col]
                $row[$col] = $t.Current.Name
                $row[$col + 'L'] = if ($tr.IsEmpty) { -1 } else { $tr.Left }
                $vl = if ($tr.IsEmpty) { $hr.Left } else { [math]::Max($tr.Left, $hr.Left) }
                $vr = if ($tr.IsEmpty) { $hr.Right } else { [math]::Min($tr.Right, $hr.Right) }
                $row[$col + 'X'] = [int](($vl + $vr) / 2)
                $row[$col + 'Y'] = if ($tr.IsEmpty) { [int](($r.Top + $r.Bottom) / 2) } else { [int]($tr.Top + $tr.Height / 2) }
            }
            $rows += [pscustomobject]$row
        } catch { }
    }
    return @($rows | Sort-Object Top)
}

function Names { return @(Cells | ForEach-Object { $_.Name } | Where-Object { $_ -ne "${tok}_hidden.jpg" }) }

function TipText {
    $best = $null
    foreach ($hp in [Drv]::Popups($script:pidNow, $script:h)) {
        try {
            $e = $AE::FromHandle($hp)
            $tips = @()
            if ($e.Current.ControlType -eq $CT::ToolTip) { $tips += $e }
            $tips += @($e.FindAll($TS::Descendants, (Cond $AE::ControlTypeProperty $CT::ToolTip)))
            foreach ($tp in $tips) {
                $cand = @($tp.Current.Name) + @($tp.FindAll($TS::Descendants, (Cond $AE::ControlTypeProperty $CT::Text)) | ForEach-Object { $_.Current.Name })
                foreach ($s in $cand) { if ($s -and (-not $best -or $s.Length -gt $best.Length)) { $best = $s } }
            }
        } catch { }
    }
    return $best
}

function Hover([int]$x, [int]$y) {
    [Mx]::Move($x + 3, $y); [Drv]::Wait(150); [Mx]::Move($x, $y)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000) { $t = TipText; if ($t) { return $t }; [Drv]::Wait(150) }
    return $null
}

function SlotOf([string]$name) {
    $c = Cells
    for ($i = 0; $i -lt $c.Count; $i++) { if ($c[$i].Name -eq $name) { return $i } }
    return -1
}

function Block([string]$raw, [string]$key) {
    $m = [regex]::Match($raw, '"' + $key + '"\s*:\s*(\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\]|null)')
    if ($m.Success) { return $m } else { return $null }
}
function Scalar([string]$raw, [string]$key) {
    $m = [regex]::Match($raw, '"' + $key + '"\s*:\s*("(?:[^"\\]|\\.)*"|null)')
    if ($m.Success) { return $m } else { return $null }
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

function FindExplorer([string]$path) {
    $url = 'file:///' + ($path -replace '\\', '/')
    $sh = New-Object -ComObject Shell.Application
    foreach ($win in @($sh.Windows())) { try { if ($win.LocationURL -and [uri]::UnescapeDataString($win.LocationURL) -ieq $url) { return $win } } catch { } }
    return $null
}

function ScrollPct { try { return ([System.Windows.Automation.ScrollPattern][Drv]::ListEl.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)).Current.VerticalScrollPercent } catch { return -1 } }

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName Microsoft.VisualBasic

">>> 앱을 켜 둔다 (최대화하지 않은 상태). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 5분). 클립보드 내용이 바뀐다. 탐색기 창이 잠깐씩 뜬다"
">>> $dir 에 시험 파일을 만들어 '$tok' 로 확인한다. 시험 파일 하나는 휴지통으로 보냈다가 휴지통에서도 지운다"
">>> 열 경계선을 끌었다가 되돌린다. 끝에 앱을 메뉴의 종료로 껐다 켜서 정렬이 기억되는지 보고, 검색 기록 · 정렬 · 검색어를 처음대로 되돌린다"
Read-Host "준비됐으면 Enter"
if (-not (Attach $hwnd)) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함"; return }
if ([Drv]::IsZoomed($hwnd)) { "창이 최대화되어 있음 → 이전 크기로 되돌린 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 10) { "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 → 창을 키우고 다시 실행"; return }
$bytes0 = [IO.File]::ReadAllBytes($cfg)
$bom = $bytes0.Length -ge 3 -and $bytes0[0] -eq 0xEF -and $bytes0[1] -eq 0xBB -and $bytes0[2] -eq 0xBF
$raw0 = [IO.File]::ReadAllText($cfg)
$bH = Block $raw0 'SearchHistory'; $bP = Block $raw0 'PinnedSearches'; $bL = Scalar $raw0 'LastSearchQuery'
if (-not $bH -or -not $bP) { "settings.json 에서 SearchHistory · PinnedSearches 를 찾지 못함 → 되돌릴 수 없어 시작하지 않는다"; return }
$h0 = Hist; $pins0 = Pins
$q0 = [Drv]::GetSearch()
$sort0 = GetSort
"검색어 '$q0' / 정렬 $sort0 / 검색 기록 $($h0.Count)개"
if ($h0.Count -gt 0) { "  처음 검색 기록: $(($h0 | ForEach-Object { "'$_'" }) -join ' · ')" }
$newQ = @($tok, "${tok}_hidden", 'hdrtrb_recycle', '$R*', '*.inf', 'sunflower', 'n' | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 최대 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }
if (-not (SetSortTo 'Name' $true)) { Tool "이름 오름차순으로 맞추지 못함"; return }

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
$hs = [IO.Directory]::CreateDirectory((Join-Path $dir 'qsys_hs'))
$hs.Attributes = [IO.FileAttributes]'Directory, Hidden, System'
Start-Sleep -Milliseconds 500
[IO.File]::WriteAllText((Join-Path $hs.FullName "${tok}_hidden.jpg"), 'x')
$deep = Join-Path $dir ('longfolder_' + ('가' * 30) + '\' + 'longfolder_' + ('나' * 30))
[IO.Directory]::CreateDirectory($deep) | Out-Null
$longName = "${tok}_long_" + ('긴이름' * 25) + '.txt'
$spec = @(
    @{ N = "${tok}_a.txt"; P = $dir; S = 100; D = '2020-01-02 03:04:00' },
    @{ N = "${tok}_b.txt"; P = $dir; S = 5000; D = '2021-02-03 04:05:00' },
    @{ N = "${tok}_c.txt"; P = $dir; S = 2000000; D = '2019-03-04 05:06:00' },
    @{ N = $longName; P = $deep; S = 10; D = '2018-04-05 06:07:00' }
)
foreach ($f in $spec) {
    $fp = Join-Path $f.P $f.N
    $fs = [IO.File]::Create($fp); $fs.SetLength($f.S); $fs.Close()
    [IO.File]::SetLastWriteTime($fp, [datetime]$f.D)
}
$dirRow = Join-Path $dir "${tok}_dir"
[IO.Directory]::CreateDirectory($dirRow) | Out-Null
[IO.Directory]::SetLastWriteTime($dirRow, [datetime]'2022-05-06 07:08:00')
$want = 5
"시험 파일 4개 · 폴더 1개 · 숨김+시스템 폴더 안 파일 1개 만듦"
$ok = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 30 -and -not $ok) {
    if ((Search $tok) -and (Cnt) -ge $want) {
        $c = Cells
        $ok = $c.Count -ge $want -and @($c | Where-Object { $_.Name -eq "${tok}_a.txt" -and $_.Size -eq '100 B' -and $_.Date -eq '20-01-02 03:04' }).Count -eq 1 -and @($c | Where-Object { $_.Name -eq $longName -and $_.Date -eq '18-04-05 06:07' }).Count -eq 1
    }
    if (-not $ok) { [Drv]::Wait(1000) }
}
if (-not $ok) { Tool ("시험 파일이 30초 안에 바뀐 크기 · 날짜로 다 나오지 않음 ('$tok' → $(Cnt)개, 기대 $want 이상) / 화면: " + ((Cells | ForEach-Object { "[$($_.Name) | $($_.Size) | $($_.Date)]" }) -join ' ')) }

if ($script:tool -eq 0) {
    ""
    "[1] DRV · 이름 · 경로 · 크기 · 수정 날짜가 올바르게 보인다"
    $c = Cells
    $bad = @()
    foreach ($f in $spec) {
        $r = $c | Where-Object { $_.Name -eq $f.N } | Select-Object -First 1
        $wantS = FmtSize $f.S; $wantD = ([datetime]$f.D).ToString('yy-MM-dd HH:mm')
        if (-not $r) { $bad += "$($f.N) 없음"; continue }
        $pathOk = $r.Path -ieq $f.P -or $r.Path -ieq (Join-Path $f.P $f.N)
        if ($r.Drive -notmatch '^D:?\\?$' -or -not $pathOk -or $r.Size -ne $wantS -or $r.Date -ne $wantD) { $bad += ("{0}: DRV '{1}' · 경로 '{2}' · 크기 '{3}' (기대 {4}) · 날짜 '{5}' (기대 {6})" -f $f.N.Substring(0, [math]::Min(20, $f.N.Length)), $r.Drive, $r.Path, $r.Size, $wantS, $r.Date, $wantD) }
    }
    $rd = $c | Where-Object { $_.Name -eq "${tok}_dir" } | Select-Object -First 1
    if (-not $rd -or $rd.Size -or $rd.Date -ne '22-05-06 07:08') { $bad += ("${tok}_dir (폴더): 크기 '{0}' (기대 빈 칸) · 날짜 '{1}' (기대 22-05-06 07:08)" -f $(if ($rd) { $rd.Size } else { '?' }), $(if ($rd) { $rd.Date } else { '?' })) }
    $ra = $c | Where-Object { $_.Name -eq "${tok}_a.txt" } | Select-Object -First 1
    Mark ($bad.Count -eq 0) ("5줄 모두 맞음 {0} (예: DRV '{1}' · 이름 '{2}' · 경로 '{3}' · 크기 '{4}' · 날짜 '{5}')" -f $(if ($bad.Count -eq 0) { '예' } else { '아니오 → ' + ($bad -join ' / ') }), $ra.Drive, $ra.Name, $ra.Path, $ra.Size, $ra.Date)

    ""
    "[2] 헤더 클릭 → 그 열로 정렬, 다시 클릭 → 역순"
    $nA = "${tok}_a.txt"; $nB = "${tok}_b.txt"; $nC = "${tok}_c.txt"; $nD = "${tok}_dir"; $nL = $longName
    $cases = @(
        @{ Col = 'Name'; Asc = $false; Want = @($nL, $nD, $nC, $nB, $nA); K = '이름 내림차순' },
        @{ Col = 'Size'; Asc = $true; Want = @($nD, $nL, $nA, $nB, $nC); K = '크기 오름차순' },
        @{ Col = 'Size'; Asc = $false; Want = @($nC, $nB, $nA, $nL, $nD); K = '크기 내림차순' },
        @{ Col = 'Date'; Asc = $true; Want = @($nL, $nC, $nA, $nB, $nD); K = '수정 날짜 오름차순' },
        @{ Col = 'Date'; Asc = $false; Want = @($nD, $nB, $nA, $nC, $nL); K = '수정 날짜 내림차순' },
        @{ Col = 'Name'; Asc = $true; Want = @($nA, $nB, $nC, $nD, $nL); K = '이름 오름차순' }
    )
    foreach ($cs in $cases) {
        if (-not (SetSortTo $cs.Col $cs.Asc)) { Tool "$($cs.K) 로 맞추지 못함 (지금 $(GetSort))"; break }
        [Drv]::Wait(500)
        $got = Names
        $short = { param($n) if ($n -eq $nL) { 'long…' } else { $n -replace "^${tok}_", '' } }
        Mark (($got -join '|') -eq ($cs.Want -join '|')) ("{0}: {1} (기대: {2})" -f $cs.K, (($got | ForEach-Object { & $short $_ }) -join ' · '), (($cs.Want | ForEach-Object { & $short $_ }) -join ' · '))
    }
    "    (자동 재검색 뒤 정렬 유지 → 0-11 sort_keep_check · 이름의 숫자 크기순 → 0-1 name_sample_check 에서 판정)"
}

if ($script:tool -eq 0) {
    ""
    "[3] 열 경계선이 보이고, 크기 · 수정 날짜는 왼쪽 정렬"
    $c = Cells
    $y0 = [int]$c[0].Top + 2; $y1 = [int]$c[$c.Count - 1].Bottom - 2
    $hy = [Drv]::RectOf('HdrName')
    $pairs = @(@('Drive', 'DRV|이름'), @('Name', '이름|경로'), @('Path', '경로|크기'), @('Size', '크기|수정날짜'))
    foreach ($pr in $pairs) {
        $rr = [Drv]::RectOf('Hdr' + $pr[0])
        $x = [int][math]::Round($rr.Right)
        $lr = [Mx]::Line($x, $y0, $y1)
        $lh = [Mx]::Line($x, [int]$hy.Top + 2, [int]$hy.Bottom - 2)
        Mark ($lr[0] -ge 0.7 -or $lh[0] -ge 0.7) ("{0} 경계선 (머리글 끝 x={1}): 행 영역 {2:P0} (x{3:+0;-0;0}) · 헤더 {4:P0} (x{5:+0;-0;0}) 높이에서 선이 보임 (기대: 어느 한쪽 70% 이상)" -f $pr[1], $x, $lr[0], $lr[1], $lh[0], $lh[1])
    }
    $shot = Join-Path $env:TEMP 'hdr_list_lines.png'
    $lr0 = [Drv]::RectOf('ResultsList')
    [Mx]::Save([int]$lr0.Left, [int]$hy.Top - 4, [int]$lr0.Width, [int]($y1 - $hy.Top + 8), $shot)
    "    (머리글과 행 부분 화면을 $shot 에 저장했다. 경계선이 '실패' 면 이 그림을 보내 주세요)"
    foreach ($col in 'Size', 'Date') {
        $ls = @($c | Where-Object { $_.($col) -and $_.($col + 'L') -ge 0 } | ForEach-Object { [int]$_.($col + 'L') })
        $hl = [int][Drv]::RectOf("Hdr$col").Left
        $spread = ($ls | Measure-Object -Maximum).Maximum - ($ls | Measure-Object -Minimum).Minimum
        $vals = @($c | Where-Object { $_.($col) } | ForEach-Object { $_.($col) })
        Mark ($spread -le 3) ("{0}: 글자 시작 위치 {1} (머리글 {2}, 글자 길이가 달라도 차이 {3}px) (기대: 왼쪽 정렬이라 차이 3px 이하 / 값: {4})" -f $(if ($col -eq 'Size') { '크기' } else { '수정 날짜' }), (($ls | Sort-Object -Unique) -join ','), $hl, $spread, ($vals -join ' · '))
    }

    ""
    "[4] 경계선 끌기 → 열 너비가 바뀌고 모든 행이 같이 움직인다 (끝나면 되돌림)"
    $rN = [Drv]::RectOf('HdrName'); $rP0 = [Drv]::RectOf('HdrPath')
    $c0 = Cells
    $gx = [int][math]::Round($rN.Right) - 1; $gy = [int]($rN.Top + $rN.Height / 2)
    $dx = [int](80 * [Drv]::Scale)
    [Mx]::Drag($gx, $gy, $gx + $dx, $gy)
    [Drv]::Wait(600)
    $rP1 = [Drv]::RectOf('HdrPath')
    $c1 = Cells
    $moves = @()
    for ($i = 0; $i -lt [math]::Min($c0.Count, $c1.Count); $i++) { $moves += [int]($c1[$i].PathL - $c0[$i].PathL) }
    $hMove = [int]($rP1.Left - $rP0.Left)
    $allSame = @($moves | Where-Object { [math]::Abs($_ - $hMove) -gt 3 }).Count -eq 0
    Mark ([math]::Abs($hMove - $dx) -le 8 -and $allSame) ("이름|경로 경계선을 {0}px 끌기 → 경로 머리글 {1}px 이동 · 행별 경로 글자 이동 {2} (기대: 약 {0}px, 모든 행이 같게)" -f $dx, $hMove, ($moves -join ','))
    $rN2 = [Drv]::RectOf('HdrName')
    $gx2 = [int][math]::Round($rN2.Right) - 1
    [Mx]::Drag($gx2, $gy, $gx2 - $hMove, $gy)
    [Drv]::Wait(600)
    $rP2 = [Drv]::RectOf('HdrPath')
    Mark ([math]::Abs($rP2.Left - $rP0.Left) -le 3) ("되돌림: 경로 머리글 위치 {0} (처음 {1})" -f [int]$rP2.Left, [int]$rP0.Left)
    [Drv]::Park()
}

if ($script:tool -eq 0) {
    ""
    "[5] 휴지통 · 숨김+시스템 폴더 안의 항목은 나오지 않는다"
    function HidCnt { [void](Search "${tok}_hidden"); return (Cnt) }
    function WaitHid([int]$want) {
        $sw = [Diagnostics.Stopwatch]::StartNew(); $n = -1
        while ($sw.Elapsed.TotalSeconds -lt 10) { $n = HidCnt; if ($n -eq $want) { break }; [Drv]::Wait(500) }
        return @($n, $sw.Elapsed.TotalSeconds)
    }
    $r1 = WaitHid 0
    Mark ($r1[0] -eq 0) ("앱이 켜진 동안 만든 폴더 qsys_hs 에 숨김+시스템을 붙이고 그 안에 만든 '${tok}_hidden.jpg' → {0}개 (기대: 0개, F5 없이)" -f $r1[0])
    $hs.Refresh(); $hs.Attributes = [IO.FileAttributes]'Directory'
    $r2 = WaitHid 1
    Mark ($r2[0] -eq 1) ("qsys_hs 의 숨김+시스템을 풀면 → {0}개 ({1:N1}초 안) (기대: 1개, 곧바로 나타남)" -f $r2[0], $r2[1])
    $hs.Refresh(); $hs.Attributes = [IO.FileAttributes]'Directory, Hidden, System'
    $r3 = WaitHid 0
    Mark ($r3[0] -eq 0) ("다시 숨김+시스템을 붙이면 → {0}개 ({1:N1}초 안) (기대: 0개, 곧바로 사라짐)" -f $r3[0], $r3[1])
    $hf = Join-Path $hs.FullName "${tok}_hidden.jpg"
    $fi = Get-Item -LiteralPath $hf -Force
    $hs.Refresh(); $hs.Attributes = [IO.FileAttributes]'Directory'
    [void](WaitHid 1)
    $fi.Attributes = [IO.FileAttributes]'Hidden, System, Archive'
    $r4 = WaitHid 0
    Mark ($r4[0] -eq 0) ("폴더는 그대로 두고 파일에만 숨김+시스템 → {0}개 ({1:N1}초 안) (기대: 0개)" -f $r4[0], $r4[1])
    $fi.Attributes = [IO.FileAttributes]'Archive'
    $r5 = WaitHid 1
    Mark ($r5[0] -eq 1) ("파일의 숨김+시스템을 풀면 → {0}개 ({1:N1}초 안) (기대: 1개)" -f $r5[0], $r5[1])
    $rb = Join-Path $dir 'hdrtrb_recycle.txt'
    [IO.File]::WriteAllText($rb, 'recycle-test')
    $sw = [Diagnostics.Stopwatch]::StartNew(); $seen = $false
    while ($sw.Elapsed.TotalSeconds -lt 20 -and -not $seen) { [void](Search 'hdrtrb_recycle'); $seen = (Cnt) -eq 1; if (-not $seen) { [Drv]::Wait(800) } }
    if (-not $seen) { Tool '휴지통 시험 파일이 검색에 나오지 않음' }
    else {
        $t0 = Get-Date
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($rb, 'OnlyErrorDialogs', 'SendToRecycleBin')
        Start-Sleep -Seconds 2
        $ri = @(Get-ChildItem -LiteralPath 'D:\$Recycle.Bin' -Recurse -Force -Filter '$I*' -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $t0.AddSeconds(-5) -and ([Text.Encoding]::Unicode.GetString([IO.File]::ReadAllBytes($_.FullName)) -match 'hdrtrb_recycle') })
        if ($ri.Count -ne 1) { Tool "휴지통에서 시험 파일의 기록을 찾지 못함 ($($ri.Count)개)" }
        else {
            $rName = '$R' + $ri[0].Name.Substring(2)
            $rPath = Join-Path $ri[0].DirectoryName $rName
            "    휴지통으로 보냄 → $rPath"
            [Drv]::Wait(1500)
            [void](Search $rName)
            $n1 = Cnt
            [void](Search '$R*')
            $vis = @(Cells | Where-Object { $_.Path -match '^[A-Za-z]:\\\$Recycle\.Bin(\\|$)' })
            $inside = @($vis | Where-Object { $_.Name -ne '$Recycle.Bin' })
            Mark ($n1 -eq 0 -and $inside.Count -eq 0) ("휴지통 안 '{0}' 검색 → {1}개 / '`$R*' 검색 화면에 휴지통 안 항목 {2}줄 (기대: 0 / 0) / 휴지통 경로가 든 줄: {3}" -f $rName, $n1, $inside.Count, $(if ($vis.Count) { ($vis | ForEach-Object { "[$($_.Name) | $($_.Path)]" }) -join ' ' } else { '없음' }))
            Remove-Item -LiteralPath $rPath, $ri[0].FullName -Force -ErrorAction SilentlyContinue
            "    휴지통에서 시험 파일 지움"
        }
    }
}

if ($script:tool -eq 0) {
    ""
    "[6] 잘린 경로 · 이름에 마우스를 올리면 전체가 툴팁으로 뜬다"
    if (-not (SetSortTo 'Name' $true)) { Tool '이름 오름차순으로 맞추지 못함' }
    [void](Search $tok)
    $r = Cells | Where-Object { $_.Name -eq $longName } | Select-Object -First 1
    if (-not $r) { Tool '긴 이름 행을 찾지 못함' }
    else {
        $tp = Hover $r.PathX $r.PathY
        Mark ($tp -and ($tp -ieq $deep -or $tp -ieq (Join-Path $deep $longName))) ("경로 칸 툴팁: '{0}' (기대: 전체 경로 {1})" -f $tp, $deep)
        [Drv]::Park(); [Drv]::Wait(600)
        $tn = Hover $r.NameX $r.NameY
        Mark ($tn -and ($tn -eq $longName -or $tn -ieq (Join-Path $deep $longName))) ("이름 칸 툴팁: '{0}' (기대: 전체 이름 {1}자)" -f $(if ($tn) { $tn.Substring(0, [math]::Min(40, $tn.Length)) + '…' } else { '' }), $longName.Length)
        [Drv]::Park(); [Drv]::Wait(600)

        ""
        "[7] 툴팁이 클릭 · 다중 선택 · 드래그 앤 드롭 · 더블클릭을 막지 않는다"
        $k = SlotOf $longName; $ka = SlotOf "${tok}_a.txt"; $kd = SlotOf "${tok}_dir"
        [void](Hover $r.PathX $r.PathY)
        [Drv]::ClickSlot($k, $false); [Drv]::Wait([Drv]::ClickGap)
        Mark ((SelCount) -eq 1) ("툴팁이 뜬 행 클릭 → 선택 {0}개 (기대: 1)" -f (SelCount))
        $ra = Cells | Where-Object { $_.Name -eq "${tok}_a.txt" } | Select-Object -First 1
        [void](Hover $r.PathX $r.PathY)
        [Drv]::ClickSlot($ka, $true); [Drv]::Wait([Drv]::ClickGap)
        Mark ((SelCount) -eq 2) ("툴팁이 뜬 채 다른 행 Ctrl+클릭 → 선택 {0}개 (기대: 2)" -f (SelCount))
        [Drv]::ClickSlot($ka, $false); [Drv]::Wait([Drv]::ClickGap)
        $dw = OpenDrop $drop
        if (-not $dw) { Tool '끌어 놓을 탐색기 창을 열지 못함' }
        else {
            [void][Drv]::Fg($script:h); [Drv]::Wait(400)
            [void](Hover $r.PathX $r.PathY)
            [Drv]::ClickSlot($k, $false); [Drv]::Wait([Drv]::ClickGap)
            [void](Hover $r.PathX $r.PathY)
            [Drv]::Drag($k, $dw.X, $dw.Y)
            $sw = [Diagnostics.Stopwatch]::StartNew(); $cp = 0
            while ($sw.ElapsedMilliseconds -lt 10000 -and $cp -lt 1) { Start-Sleep -Milliseconds 400; $cp = @(Get-ChildItem -LiteralPath $drop -File -ErrorAction SilentlyContinue).Count }
            Mark ($cp -eq 1) ("툴팁이 뜬 행을 탐색기로 끌어 놓기 → 복사된 파일 {0}개 (기대: 1)" -f $cp)
            try { $dw.Win.Quit() } catch { }
            Start-Sleep -Milliseconds 800
            Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
            [void][Drv]::Fg($script:h); [Drv]::Wait(500)
        }
        $rdr = Cells | Where-Object { $_.Name -eq "${tok}_dir" } | Select-Object -First 1
        [void](Hover $r.PathX $r.PathY)
        [Mx]::Dbl($rdr.NameX, $rdr.NameY)
        $sw = [Diagnostics.Stopwatch]::StartNew(); $ew = $null
        while ($sw.ElapsedMilliseconds -lt 8000 -and -not $ew) { Start-Sleep -Milliseconds 300; $ew = FindExplorer $dirRow; if (-not $ew) { $ew = FindExplorer $dir } }
        Mark ([bool]$ew) ("툴팁이 뜬 뒤 폴더 행 더블클릭 → 탐색기 창 열림 (그 폴더 또는 그 폴더가 든 곳) {0} (기대: 예)" -f $(if ($ew) { '예' } else { '아니오' }))
        if ($ew) { try { $ew.Quit() } catch { } }
        [void][Drv]::Fg($script:h); [Drv]::Wait(500)
    }
}

if ($script:tool -eq 0) {
    ""
    "[8] 선택 요약: 'N개 선택, 총 크기' · 합계 · 선택 해제"
    [void](Search $tok)
    $orig = [Drv]::FooterText()
    $ka = SlotOf "${tok}_a.txt"; $kb = SlotOf "${tok}_b.txt"; $kc = SlotOf "${tok}_c.txt"
    [Drv]::ClickSlot($ka, $false); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ClickSlot($kb, $true); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ClickSlot($kc, $true); [Drv]::Wait([Drv]::ClickGap)
    $wantF = '3개 선택, ' + (FmtSize (100 + 5000 + 2000000))
    $f8 = [Drv]::FooterText()
    Mark ($f8 -eq $wantF) ("a · b · c 선택 → 하단 '{0}' (기대: '{1}' = 100 + 5,000 + 2,000,000 바이트, 크기 칸은 100 B · 5 KB · 1.9 MB)" -f $f8, $wantF)
    if ($f8 -ne $wantF) {
        [Drv]::Wait(2000)
        $cs = Cells
        $parts = foreach ($nm in "${tok}_a.txt", "${tok}_b.txt", "${tok}_c.txt") {
            $cr = $cs | Where-Object { $_.Name -eq $nm } | Select-Object -First 1
            $dl = try { (Get-Item -LiteralPath (Join-Path $dir $nm) -Force -ErrorAction Stop).Length } catch { '?' }
            "{0}: 크기 칸 '{1}' · 디스크 {2} B" -f $nm, $(if ($cr) { $cr.Size } else { '(화면에 없음)' }), $dl
        }
        "    (진단) 2초 뒤 하단 '{0}' / 선택 {1}개 / {2}" -f [Drv]::FooterText(), (SelCount), ($parts -join ' / ')
    }
    foreach ($kk in $ka, $kb, $kc) { [Drv]::ClickSlot($kk, $true); [Drv]::Wait([Drv]::ClickGap) }
    Mark ([Drv]::FooterText() -eq $orig) ("선택된 행 Ctrl+클릭으로 모두 해제 → 하단 '{0}' (기대: '{1}')" -f [Drv]::FooterText(), $orig)
    [Drv]::ClickSlot($ka, $false); [Drv]::Wait([Drv]::ClickGap)
    $empty = [Drv]::SlotCount - 2
    [Drv]::ClickSlot($empty, $false); [Drv]::Wait([Drv]::ClickGap)
    Mark ([Drv]::FooterText() -eq $orig) ("하나 선택 → 빈 곳({0}번째 줄 자리) 클릭 → 하단 '{1}' (기대: '{2}')" -f ($empty + 1), [Drv]::FooterText(), $orig)

    if (Search '*.inf') {
        $ni = Cnt
        [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Ctrl(0x41); [Drv]::Wait(1500)
        $ft = [Drv]::FooterText()
        [System.Windows.Forms.Clipboard]::Clear()
        [Drv]::CtrlShift(0x43); [Drv]::Wait(1500)
        $paths = @((Get-Clipboard -Raw) -split "`r?`n" | Where-Object { $_ })
        $sum = 0L; foreach ($pp in $paths) { try { $sum += (Get-Item -LiteralPath $pp -Force -ErrorAction Stop).Length } catch { } }
        $wantF = ('{0}개 선택, {1}' -f $ni, (FmtSize $sum))
        Mark ($ni -le 20000 -and $ft -eq $wantF) ("'*.inf' {0:N0}개 Ctrl+A → 하단 '{1}' (기대: '{2}', 경로 {3:N0}줄의 실제 크기 합)" -f $ni, $ft, $wantF, $paths.Count)
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
    } else { Tool "'*.inf' 로 검색하지 못함" }

    ""
    "[9] sunflower.png 등 다운로드 파일의 크기가 실제 크기와 같다"
    if ((Search 'sunflower') -and (Cnt) -gt 0) {
        $c = @(Cells | Where-Object { $_.Size })
        $bad = @(); $sum = 0L; $nn = 0
        foreach ($r in $c) {
            $fp = if ($r.Path -match [regex]::Escape($r.Name) + '$') { $r.Path } else { Join-Path $r.Path $r.Name }
            try { $len = (Get-Item -LiteralPath $fp -Force -ErrorAction Stop).Length } catch { $bad += "$fp (읽지 못함)"; continue }
            $sum += $len; $nn++
            if ((FmtSize $len) -ne $r.Size) { $bad += "$($r.Name): 앱 '$($r.Size)' / 실제 $len B = '$(FmtSize $len)'" }
        }
        Mark ($bad.Count -eq 0 -and $nn -gt 0) ("'sunflower' 화면의 파일 {0}개: 크기 칸이 실제 크기와 같음 {1} (예: {2})" -f $nn, $(if ($bad.Count -eq 0) { '예' } else { '아니오 → ' + ($bad -join ' / ') }), (($c | Select-Object -First 3 | ForEach-Object { "$($_.Name) $($_.Size)" }) -join ' · '))
        if ($nn -eq (Cnt)) {
            [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
            [Drv]::Ctrl(0x41); [Drv]::Wait(1200)
            $wantF = ('{0}개 선택, {1}' -f $nn, (FmtSize $sum))
            Mark ([Drv]::FooterText() -eq $wantF) ("전체 선택 요약 '{0}' (기대: '{1}')" -f [Drv]::FooterText(), $wantF)
            [Drv]::Press(0x1B, $false); [Drv]::Wait(600)
        }
    } else { Write-Host "  [건너뜀] 'sunflower' 검색 결과가 없다" }
}

if ($script:tool -eq 0) {
    ""
    "[10] 결과 10만 건 이상 Ctrl+A · 대량 선택 · 해제 반복 · 스크롤 위치"
    if (-not (Search 'n')) { Tool "'n' 으로 검색하지 못함" }
    else {
        $nn = Cnt
        [Drv]::StartPing($script:h); [Drv]::ResetPing()
        [Drv]::ClickSlot(3, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Ctrl(0x41); [Drv]::Wait(1500)
        [Drv]::Park(); [Drv]::Wait(300)
        $lit = @([Drv]::Lit())
        $sn = SelCount; $pm = [Drv]::PingMax; $ph = [Drv]::PingHung
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        $nn2 = Cnt
        $note = if ($sn -ne $nn -and $sn -eq $nn2) { " · 그사이 다른 프로그램의 파일 변화로 결과가 {0:N0} → {1:N0}개로 바뀜 (Esc 뒤 하단)" -f $nn, $nn2 } else { '' }
        Mark (($sn -eq $nn -or $sn -eq $nn2) -and $ph -eq 0 -and $pm -lt 1000 -and $lit.Count -eq [Drv]::SlotCount) ("'n' {0:N0}개 Ctrl+A → 선택 {1:N0}개 · 화면 멈춤 최대 {2:N0}ms · 응답 없음 {3}번 · 강조 {4}/{5}줄{6} (기대: 전체 · 1,000ms 미만 · 0 · 모두)" -f $nn, $sn, $pm, $ph, $lit.Count, [Drv]::SlotCount, $note)
        [Drv]::ResetPing()
        for ($i = 0; $i -lt 5; $i++) {
            [Drv]::ClickSlot(3, $false); [Drv]::Wait([Drv]::ClickGap)
            [Drv]::Ctrl(0x41); [Drv]::Wait(900)
            [Drv]::Press(0x1B, $false); [Drv]::Wait(700)
        }
        $mx = [Drv]::PingMax; $hg = [Drv]::PingHung
        [Drv]::ClickSlot(4, $false); [Drv]::Wait([Drv]::ClickGap)
        $one = SelCount
        $s1 = GetSort
        [void](SetSortTo 'Size' $false)
        $s2 = GetSort
        [Drv]::ClickSlot(2, $false); [Drv]::Wait([Drv]::ClickGap)
        $one2 = SelCount
        [void](SetSortTo 'Name' $true)
        Mark ($hg -eq 0 -and $mx -lt 1000 -and $one -eq 1 -and $s2 -eq 'Size/False' -and $one2 -eq 1) ("Ctrl+A · Esc 5번 반복 (화면 멈춤 최대 {0:N0}ms · 응답 없음 {1}번) 뒤 클릭 → 선택 {2}개 · 헤더 정렬 {3} → {4} · 다시 클릭 → 선택 {5}개 (기대: 정상 동작)" -f $mx, $hg, $one, $s1, $s2, $one2)
        [Drv]::Press(0x1B, $false); [Drv]::Wait(600)
        [void][Drv]::ScrollTo(50); [Drv]::Wait(800)
        $pc0 = ScrollPct
        [Drv]::ClickSlot(3, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Ctrl(0x41); [Drv]::Wait(1200)
        [Drv]::Press(0x1B, $false); [Drv]::Wait(1200)
        $pc1 = ScrollPct
        Mark ($pc0 -gt 1 -and [math]::Abs($pc1 - $pc0) -le 0.5) ("가운데로 스크롤 → Ctrl+A → Esc: 스크롤 위치 {0:N2}% → {1:N2}% (기대: 그대로, 맨 위로 튀지 않음)" -f $pc0, $pc1)

        ""
        "[11] 스크롤이 툴팁 때문에 느려지지 않는다"
        [void][Drv]::ScrollTop(); [Drv]::Wait(500)
        $c = Cells
        $mid = $c[[int]($c.Count / 2)]
        [void](Hover $mid.PathX $mid.PathY)
        $pa = ScrollPct
        [Drv]::ResetPing()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt 40; $i++) { [Mx]::Wheel(-120); [Drv]::Wait(25) }
        [Drv]::Wait(400)
        $el = $sw.ElapsedMilliseconds
        $pb = ScrollPct
        Mark ($pb -gt $pa -and [Drv]::PingMax -lt 500 -and [Drv]::PingHung -eq 0) ("툴팁이 뜬 자리에서 휠 40번 ({0:N0}ms) → 스크롤 {1:N3}% → {2:N3}% · 화면 멈춤 최대 {3:N0}ms (기대: 움직임 · 500ms 미만)" -f $el, $pa, $pb, [Drv]::PingMax)
        [Drv]::StopPing()
        [Drv]::Park()
    }
}

""
"[12] 정렬을 바꾸고 완전 종료 → 다시 실행 → 그 정렬로 나온다 (끝에 검색 기록 · 정렬 · 검색어를 되돌림)"
[Drv]::Press(0x1B, $false); [Drv]::Wait(300)
if (-not (SetSortTo 'Size' $false)) { Tool '크기 내림차순으로 맞추지 못함' }
$name = [Drv]::ExitByMenu($script:pidNow, $script:h)
$sw = [Diagnostics.Stopwatch]::StartNew()
while ((Procs).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
if ((Procs).Count -gt 0) { Tool "앱이 종료되지 않음 → 처음 기록: $($h0 -join ', ')" }
else {
    $raw = [IO.File]::ReadAllText($cfg)
    foreach ($pair in @(@('SearchHistory', $bH, $false), @('PinnedSearches', $bP, $false), @('LastSearchQuery', $bL, $true))) {
        if (-not $pair[1]) { continue }
        $m = if ($pair[2]) { Scalar $raw $pair[0] } else { Block $raw $pair[0] }
        if ($m) { $raw = $raw.Substring(0, $m.Index) + $pair[1].Value + $raw.Substring($m.Index + $m.Length) }
    }
    [IO.File]::WriteAllText($cfg, $raw, (New-Object Text.UTF8Encoding($bom)))
    $hw = Hist
    if ((($hw -join '|') -ne ($h0 -join '|')) -or ((@(Pins) -join '|') -ne ($pins0 -join '|'))) {
        Tool ("앱을 끈 뒤 settings.json 의 검색 기록 · 고정을 처음 값으로 되돌리지 못함 (지금 기록: {0})" -f (($hw | ForEach-Object { "'$_'" }) -join ' · '))
    }
    Start-Process -FilePath $exe
    $w = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $w -and $sw.Elapsed.TotalSeconds -lt 60) { $w = Wins | Select-Object -First 1; if (-not $w) { Start-Sleep -Milliseconds 200 } }
    if (-not $w) { Tool '다시 켠 앱 창이 뜨지 않음' }
    else {
        $script:pidNow = $w.Id
        [void](Attach $w.MainWindowHandle)
        while (-not [Drv]::SearchEnabled() -and $sw.Elapsed.TotalSeconds -lt 120) { [Drv]::Wait(200) }
        [Drv]::Wait(800)
        $sAfter = GetSort
        [void][Drv]::Fg($script:h)
        $prev = [Drv]::FooterText()
        [void][Drv]::SetText($tok); [Drv]::Wait(200)
        [Drv]::ClickId('SearchButton')
        $t0 = [Diagnostics.Stopwatch]::StartNew()
        while ($t0.ElapsedMilliseconds -lt 10000 -and ([Drv]::FooterText() -eq $prev -or [Drv]::FooterText() -notmatch '개\s*결과')) { [Drv]::Wait(50) }
        [Drv]::Wait(600); [void][Drv]::ScrollTop(); [Drv]::Wait(300)
        $got = Names
        $wantO = @("${tok}_c.txt", "${tok}_b.txt", "${tok}_a.txt", $longName, "${tok}_dir")
        Mark ($sAfter -eq 'Size/False' -and ($got -join '|') -eq ($wantO -join '|')) ("다시 켠 뒤 정렬 '{0}' · '{1}' 결과 순서 {2} (기대: Size/False · 크기 큰 것부터)" -f $sAfter, $tok, (($got | ForEach-Object { if ($_ -eq $longName) { 'long…' } else { $_ -replace "^${tok}_", '' } }) -join ' · '))
        $extra = @(Hist | Where-Object { $h0 -notcontains $_ })
        if ($extra.Count -gt 0) {
            [void][Drv]::SetText(''); [Drv]::Wait(400)
            foreach ($x in $extra) {
                if (-not [Drv]::HistoryOpen($script:pidNow, $script:h)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(700) }
                $row = $null
                for ($k = 0; $k -lt 10 -and -not $row; $k++) { $row = [Drv]::HistoryRow($script:pidNow, $script:h, $x); if (-not $row) { [Drv]::Wait(200) } }
                if ($row) { [Drv]::LeftAt([int](($row[8] + $row[10]) / 2), [int](($row[9] + $row[11]) / 2)); [Drv]::Wait(900) }
            }
            if (-not (CloseHist)) { Tool '검색 기록 팝업이 닫히지 않음' }
            [Drv]::Park()
        }
    }
}

"[정리] 시험 폴더 · 끌어 놓기 폴더 지우기 · 정렬 · 검색어 되돌림"
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
if (Test-Path -LiteralPath $dir) { Get-ChildItem -LiteralPath $dir -Recurse -Force | ForEach-Object { try { $_.Attributes = 'Normal' } catch { } }; Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
Remove-Item -LiteralPath $drop -Recurse -Force -ErrorAction SilentlyContinue
if ((Wins).Count -ge 1) {
    $p0 = $sort0 -split '/'
    if ($sort0 -ne '?') { [void](SetSortTo $p0[0] ($p0[1] -eq 'True')) }
    [void][Drv]::Fg($script:h)
    if ($q0) { if ($h0 -contains $q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) } else { [void][Drv]::SetText($q0) } } else { [void][Drv]::SetText('') }
    $h9 = Hist; $p9 = Pins
    Mark ((($h9 -join '|') -eq ($h0 -join '|')) -and (($p9 -join '|') -eq ($pins0 -join '|'))) ("검색 기록 · 고정이 처음과 같다 (기록 {0}→{1}개 · 고정 {2}→{3}개)" -f $h0.Count, $h9.Count, $pins0.Count, $p9.Count)
    $lost = @($h0 | Where-Object { $h9 -notcontains $_ })
    if ($lost.Count -gt 0) { "  사라진 검색 기록: $(($lost | ForEach-Object { "'$_'" }) -join ' · ') → 손으로 다시 검색해 넣는다" }
    $sNow = GetSort
    Mark ($sNow -eq $sort0) ("정렬이 처음과 같다 (처음 {0} → 지금 {1})" -f $sort0, $sNow)
    "  지금 정렬 $(GetSort) / 검색어 '$([Drv]::GetSearch())' / 시험 폴더 남음: $(if (Test-Path -LiteralPath $dir) { '예' } else { '아니오' })"
}

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 열 표시 · 정렬 · 경계선 · 왼쪽 정렬 · 휴지통 · 숨김 제외 · 툴팁 · 선택 요약 · 대량 선택 · 스크롤 · 정렬 기억이 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
