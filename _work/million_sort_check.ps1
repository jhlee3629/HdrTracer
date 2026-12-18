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




    public static string[] VisNames()
    {
        var items = new List<KeyValuePair<double, string>>();
        try
        {
            var lr = ListEl.Current.BoundingRectangle;
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                try
                {
                    var r = it.Current.BoundingRectangle;
                    if (r.IsEmpty || r.Top < lr.Top - 2 || r.Bottom > lr.Bottom + 2) continue;
                    items.Add(new KeyValuePair<double, string>(r.Top, string.Join("\t", Texts(it))));
                }
                catch { }
            }
        }
        catch { }
        items.Sort((a, b) => a.Key.CompareTo(b.Key));
        var res = new string[items.Count];
        for (int i = 0; i < items.Count; i++) res[i] = items[i].Value;
        return res;
    }

    public static string Ids()
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                res.Add(string.Join(".", it.GetRuntimeId()));
                if (res.Count >= 5) break;
            }
        }
        catch { }
        return string.Join("|", res);
    }

    public static long HeaderFlip(string id, int ms)
    {
        string ids0 = Ids();
        var sw = Stopwatch.StartNew();
        ClickId(id);
        while (sw.ElapsedMilliseconds < ms)
        {
            string now = Ids();
            if (now != "" && now != ids0) return sw.ElapsedMilliseconds;
            Thread.Sleep(5);
        }
        return -1;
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

    static string LP2(string p) { return p.Length >= 248 && !p.StartsWith(@"\\?\") ? @"\\?\" + p : p; }

    static string IdOf(string p, out int links)
    {
        links = -1;
        IntPtr h;
        try { h = CreateFileW(LP2(p), 0x80, 7, IntPtr.Zero, 3, 0x02000000, IntPtr.Zero); } catch { return null; }
        if (h == new IntPtr(-1) || h == IntPtr.Zero) return null;
        try { BHFI i; if (!GetFileInformationByHandle(h, out i)) return null; links = (int)i.Links; return i.Serial.ToString("X8") + ":" + i.IdxHigh.ToString("X8") + i.IdxLow.ToString("X8"); } catch { return null; } finally { CloseHandle(h); }
    }

    static bool InUse(string p)
    {
        try { using (new FileStream(LP2(p), FileMode.Open, FileAccess.Read, FileShare.None)) { } return false; } catch (IOException) { return true; } catch { return false; }
    }

    public static string[] SizeRange(string file, long lo, long hi, DateTime since)
    {
        var rows = Read(file);
        int n = 0, appBad = 0, blank = 0, dirs = 0, realBad = 0, open = 0, recent = 0, miss = 0, noN = 0;
        long minApp = long.MaxValue, maxApp = -1;
        var ex = new List<string>();
        foreach (var r in rows)
        {
            n++;
            if (r[0].IndexOf("n", StringComparison.OrdinalIgnoreCase) < 0) noN++;
            if (r.Length < 3 || r[2].Trim() == "") { blank++; if (ex.Count < 5) ex.Add("크기 빈 칸: " + r[1]); continue; }
            long s;
            if (!long.TryParse(r[2], out s)) { blank++; continue; }
            if (s < minApp) minApp = s;
            if (s > maxApp) maxApp = s;
            if (s < lo || s > hi) { appBad++; if (ex.Count < 5) ex.Add("앱 크기가 범위 밖 " + s.ToString("N0") + " B: " + r[1]); continue; }
            string p = LP2(r[1]);
            try
            {
                if (Directory.Exists(p)) { dirs++; if (ex.Count < 5) ex.Add("폴더 섞임: " + r[1]); continue; }
                var fi = new FileInfo(p);
                if (!fi.Exists) { miss++; continue; }
                long len = fi.Length;
                if (len >= lo && len <= hi) continue;
                if (fi.LastWriteTime >= since) { recent++; continue; }
                if (InUse(r[1])) { open++; continue; }
                realBad++;
                if (ex.Count < 5) ex.Add("디스크 크기가 범위 밖 (앱 " + s.ToString("N0") + " B / 디스크 " + len.ToString("N0") + " B): " + r[1]);
            }
            catch { miss++; }
        }
        return new string[] { n.ToString(), appBad.ToString(), blank.ToString(), dirs.ToString(), realBad.ToString(), open.ToString(), recent.ToString(), miss.ToString(), noN.ToString(), (minApp == long.MaxValue ? "-" : minApp.ToString("N0")), (maxApp < 0 ? "-" : maxApp.ToString("N0")), string.Join(" / ", ex) };
    }

    public static string[] LinkGroups(string file)
    {
        var rows = Read(file);
        var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        int dup = 0, unread = 0, sizeBad = 0, blank = 0;
        var groups = new Dictionary<string, List<string>>();
        var linksOf = new Dictionary<string, int>();
        var sizeOf = new Dictionary<string, string>();
        var ex = new List<string>();
        foreach (var r in rows)
        {
            if (!seen.Add(r[1])) { dup++; continue; }
            if (r.Length < 3 || r[2].Trim() == "") { blank++; continue; }
            int links;
            string id = IdOf(r[1], out links);
            if (id == null) { unread++; continue; }
            long disk = -1;
            try { disk = new FileInfo(LP2(r[1])).Length; } catch { }
            if (r[2] != disk.ToString()) { sizeBad++; if (ex.Count < 5) ex.Add("크기 다름 (앱 " + r[2] + " B / 디스크 " + disk + " B): " + r[1]); }
            if (!groups.ContainsKey(id)) { groups[id] = new List<string>(); linksOf[id] = links; sizeOf[id] = disk.ToString(); }
            groups[id].Add(r[1]);
        }
        var parts = new List<string>();
        int missing = 0;
        foreach (var kv in groups)
        {
            int l = linksOf[kv.Key];
            parts.Add(kv.Value.Count + "/" + l + "곳 · " + sizeOf[kv.Key] + " B");
            if (kv.Value.Count < l) missing += l - kv.Value.Count;
        }
        return new string[] { rows.Count.ToString(), groups.Count.ToString(), string.Join(" | ", parts), missing.ToString(), dup.ToString(), sizeBad.ToString(), blank.ToString(), unread.ToString(), string.Join(" / ", ex) };
    }

    public static string[] Dups(string file, string drive)
    {
        var rows = Read(file);
        var cnt = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        int other = 0;
        foreach (var r in rows)
        {
            if (!r[1].StartsWith(drive, StringComparison.OrdinalIgnoreCase)) other++;
            int c; cnt.TryGetValue(r[1], out c); cnt[r[1]] = c + 1;
        }
        var ex = new List<string>();
        int d = 0;
        foreach (var kv in cnt) if (kv.Value > 1) { d++; if (ex.Count < 5) ex.Add(kv.Value + "번: " + kv.Key); }
        return new string[] { rows.Count.ToString(), cnt.Count.ToString(), d.ToString(), other.ToString(), string.Join(" / ", ex) };
    }

    public static string[] IfJs(string fileAll, string fileGt, long limit)
    {
        var all = Read(fileAll);
        var gt = Read(fileGt);
        var inGt = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var r in gt) inGt.Add(r[1]);
        int wa = 0, waZero = 0, blank = 0, sizeBad = 0, denied = 0, miss = 0, ok = 0, need = 0, missingInGt = 0, wrongInGt = 0;
        var ex = new List<string>();
        foreach (var r in all)
        {
            bool isWa = r[1].IndexOf(@"\WindowsApps\", StringComparison.OrdinalIgnoreCase) >= 0;
            if (isWa) wa++;
            if (r.Length < 3 || r[2].Trim() == "") { blank++; if (ex.Count < 5) ex.Add("크기 빈 칸: " + r[1]); continue; }
            long s = long.Parse(r[2]);
            if (isWa && s == 0) waZero++;
            if (s > limit) { need++; if (!inGt.Contains(r[1])) { missingInGt++; if (ex.Count < 5) ex.Add(">" + limit + "B 검색에 빠짐 (" + s + " B): " + r[1]); } }
            try
            {
                var fi = new FileInfo(LP2(r[1]));
                if (!fi.Exists) { if (!Directory.Exists(LP2(r[1]))) miss++; continue; }
                if (fi.Length != s) { sizeBad++; if (ex.Count < 5) ex.Add("크기 다름 (앱 " + s + " B / 디스크 " + fi.Length + " B): " + r[1]); } else ok++;
            }
            catch { denied++; }
        }
        foreach (var r in gt)
        {
            long s;
            if (r.Length < 3 || !long.TryParse(r[2], out s) || s <= limit) { wrongInGt++; if (ex.Count < 5) ex.Add(">" + limit + "B 검색에 " + limit + " B 이하 (" + (r.Length > 2 ? r[2] : "") + " B): " + r[1]); }
        }
        return new string[] { all.Count.ToString(), wa.ToString(), waZero.ToString(), blank.ToString(), ok.ToString(), sizeBad.ToString(), denied.ToString(), miss.ToString(), gt.Count.ToString(), need.ToString(), missingInGt.ToString(), wrongInGt.ToString(), string.Join(" / ", ex) };
    }

    public static string[] DateFrom(string file, DateTime from)
    {
        var rows = Read(file);
        var ci = System.Globalization.CultureInfo.InvariantCulture;
        int n = 0, dirs = 0, files = 0, appBad = 0, realBad = 0, blank = 0, miss = 0, noN = 0;
        DateTime minApp = DateTime.MaxValue;
        var ex = new List<string>();
        foreach (var r in rows)
        {
            n++;
            if (r[0].IndexOf("n", StringComparison.OrdinalIgnoreCase) < 0) { noN++; if (ex.Count < 5) ex.Add("이름에 n 없음: " + r[1]); }
            if (r.Length < 4 || r[3].Trim() == "") { blank++; if (ex.Count < 5) ex.Add("날짜 빈 칸: " + r[1]); continue; }
            DateTime t;
            if (!DateTime.TryParseExact(r[3], "yy-MM-dd HH:mm", ci, System.Globalization.DateTimeStyles.None, out t)) { blank++; continue; }
            if (t < minApp) minApp = t;
            string p = LP2(r[1]);
            DateTime real;
            bool isDir;
            try
            {
                if (Directory.Exists(p)) { isDir = true; real = Directory.GetLastWriteTime(p); }
                else if (File.Exists(p)) { isDir = false; real = File.GetLastWriteTime(p); }
                else { miss++; continue; }
            }
            catch { miss++; continue; }
            if (isDir) dirs++; else files++;
            if (t < from) { appBad++; if (ex.Count < 5) ex.Add("앱 날짜가 기준 이전 " + r[3] + ": " + r[1]); continue; }
            if (real < from) { realBad++; if (ex.Count < 5) ex.Add("디스크 날짜가 기준 이전 (앱 " + r[3] + " / 디스크 " + real.ToString("yy-MM-dd HH:mm") + "): " + r[1]); }
        }
        return new string[] { n.ToString(), dirs.ToString(), files.ToString(), appBad.ToString(), realBad.ToString(), blank.ToString(), miss.ToString(), noN.ToString(), (minApp == DateTime.MaxValue ? "-" : minApp.ToString("yyyy-MM-dd HH:mm")), string.Join(" / ", ex) };
    }

    public static string[] AllSizes(string file, DateTime since)
    {
        var rows = Read(file);
        int n = 0, files = 0, dirs = 0, blank = 0, zeroBad = 0, bad = 0, recent = 0, open = 0, miss = 0;
        var ex = new List<string>();
        foreach (var r in rows)
        {
            n++;
            string p = LP2(r[1]);
            FileInfo fi;
            try { fi = new FileInfo(p); if (!fi.Exists) { if (Directory.Exists(p)) dirs++; else miss++; continue; } } catch { miss++; continue; }
            files++;
            long len; DateTime w;
            try { len = fi.Length; w = fi.LastWriteTime; } catch { miss++; continue; }
            string s = r.Length > 2 ? r[2].Trim() : "";
            long app;
            bool blankRow = s == "" || !long.TryParse(s, out app);
            if (blankRow) app = -1; else app = long.Parse(s);
            if (!blankRow && app == len) continue;
            if (w >= since) { recent++; continue; }
            if (InUse(r[1])) { open++; continue; }
            if (blankRow) { blank++; if (ex.Count < 5) ex.Add("크기 빈 칸 (디스크 " + len.ToString("N0") + " B): " + r[1]); continue; }
            if (app == 0) zeroBad++;
            bad++;
            if (ex.Count < 5) ex.Add("앱 " + app.ToString("N0") + " B / 디스크 " + len.ToString("N0") + " B: " + r[1]);
        }
        return new string[] { n.ToString(), files.ToString(), dirs.ToString(), blank.ToString(), zeroBad.ToString(), bad.ToString(), recent.ToString(), open.ToString(), miss.ToString(), string.Join(" / ", ex) };
    }

    public static string[] TestRows(string file, string mark)
    {
        var rows = Read(file);
        var res = new List<string>();
        for (int i = 0; i < rows.Count; i++) if (rows[i][1].IndexOf(mark, StringComparison.OrdinalIgnoreCase) >= 0) res.Add(i + "|" + rows[i][0]);
        return new string[] { rows.Count.ToString(), string.Join("\n", res) };
    }
}
'@

Add-Type -AssemblyName System.Windows.Forms

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) { if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" } }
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
$csv = Join-Path $env:TEMP 'hdr_m1_check.csv'
$pid0 = $p.Id
$menuName = '결과 내보내기 (CSV)'
$dir = 'D:\HdrTracer_m1_test'
$tf = '힣시범 폴더'
$sub = Join-Path $dir $tf
$fn = { param($k) "힣시범 파일_$k.txt" }
$Qa = '*'
$Qn = 'n'
$Qs = @($Qa, $Qn)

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
function Ms { $t = [Drv]::FooterText(); if ($t -match '\((\d+)\s*ms\)') { return [int]$Matches[1] } else { return -1 } }
function Med($a) { $s = @($a | Sort-Object); if ($s.Count -eq 0) { return -1 }; return $s[[int][Math]::Floor($s.Count / 2)] }
$want = @($tf) + @(9..0 | ForEach-Object { & $fn $_ })
function TopNames {
    $vis = @()
    for ($try = 0; $try -lt 4; $try++) {
        $vis = @()
        foreach ($line in [Drv]::VisNames()) { foreach ($t in ($line -split "`t")) { if ($want -contains $t) { $vis += $t; break } } }
        if ($vis.Count -eq $want.Count) { break }
        [Drv]::Wait(500)
    }
    return ,$vis
}
function CsvOrder([string]$label) {
    if (Export2Csv) {
        $r = [Chk]::TestRows($csv, '\HdrTracer_m1_test\')
        $got = @($r[1] -split "`n" | Where-Object { $_ } | ForEach-Object { $p = $_ -split '\|', 2; [pscustomobject]@{ I = [int]$p[0]; N = $p[1] } })
        $names = @($got | ForEach-Object { $_.N })
        $idx = @($got | ForEach-Object { $_.I })
        $consec = ($idx.Count -gt 0 -and ($idx[-1] - $idx[0]) -eq ($idx.Count - 1))
        $ok = (($names -join '|') -eq ($want -join '|')) -and $consec
        Mark $ok ("{0}: CSV {1:N0}줄 중 시험 항목 {2}개가 {3}번째 줄부터 {4} · 순서 {5} (기대: {6} 의 순서로 차례로)" -f $label, [int]$r[0], $names.Count, $(if ($idx.Count) { '{0:N0}' -f ($idx[0] + 1) } else { '-' }), $(if ($consec) { '붙어 있음' } else { '떨어져 있음' }), (($names | ForEach-Object { $_ -replace '^힣시범 ', '' }) -join ' · '), (($want | ForEach-Object { $_ -replace '^힣시범 ', '' }) -join ' · '))
    }
}
function Export2Csv {
    $e = ExportTo $csv
    if ($e) { [void][Drv]::CloseDialogs($pid0); if ([Drv]::FindMenu($pid0, $hwnd)) { [Drv]::Press(0x1B, $false) }; [Drv]::Wait(800); $e = ExportTo $csv }
    if ($e) { Tool "CSV 저장 실패: $e"; return $false }
    return $true
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 4분)"
">>> 내 시범 폴더는 건드리지 않는다. 대신 '$sub' 에 '힣시범 파일_0~9.txt' 를 만든다 ('힣' 은 한글 마지막 글자라 이름 내림차순 맨 위에 온다. 앱이 켜진 뒤 만들어 인덱스 맨 끝에 붙는다)"
">>> '*' 검색(100만 개 넘음) · 이름 내림차순에서 화면 맨 위와 CSV(메뉴 → '결과 내보내기 (CSV)' → $csv)로 순서를 본다"
">>> 끝나면 시험 폴더 · CSV 를 지우고, 기록에 새로 들어간 검색어를 지우고, 정렬 · 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::El('HdrName') -or -not [Drv]::El('HdrSize')) { "검색창 · 하단 · 헤더를 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함"; return }
$q0 = [Drv]::GetSearch()
$sort0 = GetSort
$h0 = Hist
if (-not $script:histOk -or $sort0 -eq '?') { "설정 파일($cfg)을 읽지 못해 처음 검색 기록 · 정렬을 알 수 없음 → 시작하지 않음"; return }
$newQ = @($Qs | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 정렬 $sort0 / 검색 기록 $($h0.Count)개"
$sp0 = $sort0 -split '/'
$scol = $sp0[0]; $sasc = ($sp0[1] -eq 'True')
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($sub) | Out-Null
foreach ($k in 0..9) { [IO.File]::WriteAllText((Join-Path $sub (& $fn $k)), "$k") }
[Drv]::Wait(3000)

""
"[2] '*' 검색 · 이름 내림차순 → 맨 위에 시범 폴더, 시범 파일_9 … _0 이 차례로"
if (-not (SearchFor $Qa)) { Tool "'*' 로 검색하지 못함" }
elseif (-not (SetSortTo 'Name' $false)) { Tool "이름 내림차순으로 맞추지 못함 (지금 $(GetSort))" }
else {
    [Drv]::Wait(1500); [void][Drv]::ScrollTop(); [Drv]::Wait(800)
    $foot = [Drv]::FooterText()
    $top = TopNames
    Mark ($foot -match '1,000,000\+' -and $top.Count -eq $want.Count) ("하단 '{0}' (100만 개를 넘어 잘림 표시) · 맨 위 화면에 보이는 시험 항목 {1}/{2}개 (기대: '1,000,000+' · 11/11)" -f $foot, $top.Count, $want.Count)
    CsvOrder "이름 내림차순"
}

if (Go) {
    ""
    "[1] '*' · 이름 내림차순에서 '힣시범 파일_0.txt' 를 지웠다 다시 만들기 → 1초 안에 _1 바로 아래에 나타난다"
    $f0 = Join-Path $sub (& $fn 0)
    Remove-Item -LiteralPath $f0 -Force
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::ItemTexts((& $fn 0))) { [Drv]::Wait(100) }
    $goneMs = $sw.ElapsedMilliseconds
    [Drv]::Wait(1500)
    [IO.File]::WriteAllText($f0, '0')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $seen = -1
    while ($sw.ElapsedMilliseconds -lt 10000) { if ([Drv]::ItemTexts((& $fn 0))) { $seen = $sw.ElapsedMilliseconds; break }; [Drv]::Wait(50) }
    [Drv]::Wait(800)
    $top = TopNames
    Mark ($seen -ge 0 -and $seen -le 1500 -and (($top -join '|') -eq ($want -join '|'))) ("지운 뒤 {0:N1}초에 목록에서 사라짐 → 다시 만든 뒤 {1} · 맨 위 화면 순서 {2} (기대: 1초 안팎 · 폴더 · _9 … _1 · _0)" -f ($goneMs / 1000), $(if ($seen -ge 0) { "{0:N1}초에 나타남" -f ($seen / 1000) } else { '10초 동안 안 나타남' }), (($top | ForEach-Object { $_ -replace '^힣시범 ', '' }) -join ' · '))
    CsvOrder "다시 만든 뒤"
}

if (Go) {
    ""
    "[2] (이어서) 크기 헤더 → 다시 이름 헤더(내림차순) → 같은 결과 (100만 개가 넘으면 전체를 다시 검색해 정렬)"
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if (-not (SetSortTo 'Size' $false) -or -not (SetSortTo 'Name' $false)) { Tool "크기 → 이름 내림차순으로 바꾸지 못함 (지금 $(GetSort))" }
    else {
        [Drv]::Wait(1500); [void][Drv]::ScrollTop(); [Drv]::Wait(800)
        $top = TopNames
        Mark (($top -join '|') -eq ($want -join '|')) ("크기 → 이름 내림차순 뒤 맨 위 화면 순서 {0} · 하단 '{1}' (기대: 폴더 · _9 … _0)" -f (($top | ForEach-Object { $_ -replace '^힣시범 ', '' }) -join ' · '), [Drv]::FooterText())
        CsvOrder "크기 → 이름 내림차순 뒤"
    }
}

if (Go) {
    ""
    "[4] '*' 검색 속도 (이름 내림차순, 3번, 하단 ms)"
    $ms = @()
    for ($k = 0; $k -lt 3; $k++) { if (SearchFor $Qa) { $ms += Ms } }
    $m = Med $ms
    Mark ($ms.Count -eq 3 -and $m -ge 0 -and $m -lt 2000) ("'*' {0}: {1} ms (중앙 {2}) (기대: 2,000ms 미만 · 참고: 4-4 의 '*' 이름 정렬 566~615ms)" -f [Drv]::FooterText(), ($ms -join ' · '), $m)
}

if (Go) {
    ""
    "[3] 결과가 100만 개 미만인 검색('n')에서 헤더 정렬 · 역순 전환이 즉시 된다"
    if (-not (SearchFor $Qn)) { Tool "'n' 으로 검색하지 못함" }
    else {
        [void][Drv]::Fg($hwnd); [void](CloseHist)
        $res = @()
        foreach ($h in 'HdrSize', 'HdrSize', 'HdrDate', 'HdrDate', 'HdrName', 'HdrName') {
            $t = [Drv]::HeaderFlip($h, 5000)
            $res += "{0} {1}" -f ($h -replace '^Hdr', ''), $(if ($t -ge 0) { "${t}ms" } else { '안 바뀜' })
            [Drv]::Wait(1200)
        }
        $bad = @($res | Where-Object { $_ -notmatch ' (\d+)ms$' -or [int]$Matches[1] -ge 1000 })
        Mark ($bad.Count -eq 0) ("'n' {0:N0}개 · 헤더를 누른 뒤 목록 순서가 바뀔 때까지: {1} (기대: 모두 1,000ms 미만, 같은 헤더 두 번째는 역순 전환)" -f (Cnt), ($res -join ' · '))
    }
}

""
"[정리] 시험 폴더 · CSV 지우기 · 정렬 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[void][Drv]::Fg($hwnd)
[void](SetSortTo $scol $sasc)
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
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and (GetSort) -eq $sort0) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} (처음 {3}) / 시험 폴더 남음 {4} / CSV 남음 {5} / 검색어 '{6}'" -f $h0.Count, $h9.Count, (GetSort), $sort0, (Test-Path -LiteralPath $dir), (Test-Path -LiteralPath $csv), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 100만 개가 넘는 '*' 에서도 새로 만든 파일이 이름 정렬 자리에 바로 나오고, 헤더를 바꿨다 돌아와도 같으며, 100만 개 미만 검색의 헤더 정렬이 즉시 되고, '*' 검색 속도가 기준 안이다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
