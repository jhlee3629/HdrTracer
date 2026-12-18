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

function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '개 선택') { return 0 }; return (Num $t) }
function Hist {
    for ($i = 0; $i -lt 10; $i++) {
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; $script:histOk = $true; return @($j.SearchHistory | Where-Object { $_ }) } catch { Start-Sleep -Milliseconds 200 }
    }
    $script:histOk = $false
    return @()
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

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer_ark_test'
$note = Join-Path $dir 'hdrark_note.txt'
$probe = Join-Path $dir 'thumbark_probe.txt'
$Mark0 = '__hdr_resel_keep_check__'
$pid0 = $p.Id
$Qh = 'thumb*'

function Save([int]$k) {
    $txt = 'note ' + ('x' * (10 * $k))
    if ($k % 2 -eq 1) { [IO.File]::WriteAllText($note, $txt) }
    else { $tmp = $note + '.tmp'; [IO.File]::WriteAllText($tmp, $txt); [IO.File]::Replace($tmp, $note, [NullString]::Value) }
}
function Rows { return @([Drv]::VisRows()) }
function Unsel($rows) { return @($rows | Where-Object { $_ -like 'U|*' -and $_ -notmatch 'thumbark_probe' }) }
function SelNames($rows) { return @($rows | Where-Object { $_ -like 'S|*' } | ForEach-Object { $_.Substring(2) } | Sort-Object) }
function Short([string]$s) { $x = ($s -split ' · ') | Where-Object { $_ -match '\\' } | Select-Object -First 1; if ($x) { return $x } else { return $s } }
function Go { return ($script:tool -eq 0) }

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 2분). 클립보드 내용이 바뀐다. 확인용 '다른 앱' 창이 잠깐 뜬다"
">>> $dir 에 메모장 대신 쓸 파일 'hdrark_note.txt' 를 만들어 여러 번 저장(그 자리에 쓰기 · 바꿔 넣기)하고, 재검색이 돌았는지 보려고 'thumbark_probe.txt' 를 만들었다 지운다"
">>> '$Qh' 로 검색한다. 끝나면 시험 폴더를 지우고, 기록에 새로 들어간 검색어를 지우고, 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 8) { "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 → 창을 키우고 다시 실행"; return }
$q0 = [Drv]::GetSearch()
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$newQ = @($Qh | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 1개 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 검색 기록 $($h0.Count)개"
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
Save 1
[Drv]::Wait(1500)

$NT = -1
if (-not (Search $Qh)) { Tool "'$Qh' 로 검색하지 못함" } else { $NT = Cnt; if ($NT -le 20) { Tool "'$Qh' 결과가 $NT 개라 시험하기에 적음" } }

if (Go) {
    ""
    "[1] '$Qh' Ctrl+A → 메모장처럼 다른 앱에서 저장을 여러 번 → 앱으로 돌아와도 맨 아래까지 전부 강조"
    if ((SelAll $NT) -lt 0) { Tool "Ctrl+A 로 $NT 개가 선택되지 않음 ($(SelCount))" }
    else {
        [void][Drv]::OpenOther(); [Drv]::Wait(800)
        for ($k = 2; $k -le 7; $k++) { Save $k; [Drv]::Wait(1500) }
        [IO.File]::WriteAllText($probe, 'p'); [Drv]::Wait(3000)
        [Drv]::AltTab(); [Drv]::Wait(1200)
        if ([Drv]::GetForegroundWindow() -ne $hwnd) { [void][Drv]::Fg($hwnd); [Drv]::Wait(500) }
        [Drv]::CloseOther(); [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
        [Drv]::Park()
        $c1 = SelCount
        [void][Drv]::ScrollTop(); [Drv]::Wait(600); $rt = Rows; $ut = Unsel $rt
        [void][Drv]::ScrollTo(100); [Drv]::Wait(800); $rb = Rows; $ub = Unsel $rb
        $pv = @($rt + $rb | Where-Object { $_ -match 'thumbark_probe' })
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        $cnt2 = Cnt
        Mark ($c1 -eq $NT -and $ut.Count -eq 0 -and $ub.Count -eq 0 -and $rt.Count -gt 0 -and $rb.Count -gt 0) ("저장 6번(그 자리 3 · 바꿔 넣기 3) 뒤: 선택 {0:N0}/{1:N0}개 · 맨 위 화면 선택 안 된 줄 {2}/{3} · 맨 아래 화면 선택 안 된 줄 {4}/{5} (기대: 전부 선택 · 0 · 0){6}" -f $c1, $NT, $ut.Count, $rt.Count, $ub.Count, $rb.Count, $(if ($ub.Count -gt 0) { ' / 빠진 줄: ' + (($ub | ForEach-Object { Short $_.Substring(2) }) -join ', ') } else { '' }))
        Mark ($cnt2 -eq $NT + 1) ("재검색이 실제로 돌았는가: 새 파일 thumbark_probe.txt 가 들어가 결과 {0:N0} → {1:N0}개 (Esc 뒤 하단) · 화면에서 그 줄은 선택 안 됨 {2} (기대: {3:N0}개 · 새 줄은 선택 안 됨)" -f $NT, $cnt2, $(if ($pv.Count -eq 0) { '(화면 밖)' } elseif (@($pv | Where-Object { $_ -like 'U|*' }).Count -eq $pv.Count) { '예' } else { '아니오' }), ($NT + 1))
        Remove-Item -LiteralPath $probe -Force
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 8000 -and (Cnt) -ne $NT) { [Drv]::Wait(200) }
    }
}

if (Go) {
    ""
    "[2] 우클릭 메뉴에서 항목을 누른 뒤에도 전체 선택이 유지된다"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400)
    if ((SelAll $NT) -lt 0) { Tool "Ctrl+A 로 $NT 개가 선택되지 않음 ($(SelCount))" }
    else {
        foreach ($item in '경로 복사', '이름 복사') {
            Set-Clipboard -Value $Mark0
            $e = Ctx $item
            if ($e) { Tool $e; break }
            $ln = Lines (Clip)
            NoticeWait
            [Drv]::Park()
            $c = SelCount
            [void][Drv]::ScrollTo(100); [Drv]::Wait(700); $ub = Unsel (Rows)
            [void][Drv]::ScrollTop(); [Drv]::Wait(500); $ut = Unsel (Rows)
            Mark ($ln.Count -eq $NT -and $c -eq $NT -and $ub.Count -eq 0 -and $ut.Count -eq 0) ("우클릭 → {0} → 복사된 줄 {1:N0} · 그 뒤 선택 {2:N0}/{3:N0}개 · 맨 위 · 맨 아래 화면 선택 안 된 줄 {4} · {5} (기대: 전체 · 전체 · 0 · 0)" -f $item, $ln.Count, $c, $NT, $ut.Count, $ub.Count)
        }
        [Drv]::Press(0x1B, $false); [Drv]::Wait(600)
    }
}

if (Go) {
    ""
    "[3] 몇 개만 골라 둔 선택도 한동안 두어도 유지된다 (약 30초 동안 저장 · 새 파일로 재검색 여러 번)"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400)
    [Drv]::ClickSlot(1, $false); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ClickSlot(3, $true); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::ClickSlot(5, $true); [Drv]::Wait([Drv]::ClickGap)
    [Drv]::Park(); [Drv]::Wait(400)
    $s0 = SelNames (Rows)
    if ((SelCount) -ne 3 -or $s0.Count -ne 3) { Tool "Ctrl+클릭으로 3개를 고르지 못함 (선택 $(SelCount) · 화면 $($s0.Count))" }
    else {
        $marks = @()
        for ($k = 8; $k -le 10; $k++) { Save $k; [Drv]::Wait(3000); $marks += SelCount }
        [IO.File]::WriteAllText($probe, 'p'); [Drv]::Wait(4000); $marks += SelCount
        Remove-Item -LiteralPath $probe -Force; [Drv]::Wait(4000); $marks += SelCount
        [Drv]::Wait(8000)
        [Drv]::Park()
        $s1 = SelNames (Rows)
        $c = SelCount
        Mark ($c -eq 3 -and @($marks | Where-Object { $_ -ne 3 }).Count -eq 0 -and ($s1 -join '|') -eq ($s0 -join '|')) ("저장 3번 · 새 파일 생성 · 삭제(재검색 5번) 동안 선택 개수 {0} → 약 30초 뒤 {1}개 · 같은 항목 {2} (기대: 매번 3 · 3개 · 예) / {3}" -f ($marks -join ' · '), $c, $(if (($s1 -join '|') -eq ($s0 -join '|')) { '예' } else { '아니오' }), (($s1 | ForEach-Object { Short $_ }) -join ', '))
        [Drv]::Press(0x1B, $false); [Drv]::Wait(500)
    }
}

""
"[정리] 시험 폴더 지우기 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
[Drv]::CloseOther()
CloseMenu
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[void][Drv]::Fg($hwnd)
if ((SelCount) -gt 0) { [Drv]::Press(0x1B, $false); [Drv]::Wait(500) }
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
    for ($j = 0; $j -lt 4 -and [Drv]::HistoryOpen($pid0, $hwnd); $j++) { if ($j -lt 2) { [Drv]::Press(0x1B, $false) } else { [Drv]::ClickId('FooterText') }; [Drv]::Wait(400) }
    [Drv]::Park()
}
[void][Drv]::Fg($hwnd)
if ($q0) { if ($h0 -contains $q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) } else { [void][Drv]::SetText($q0) } } else { [void][Drv]::SetText('') }
try { [System.Windows.Forms.Clipboard]::Clear() } catch { }
$h9 = Hist
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|')) ("검색 기록이 처음과 같다 ({0}→{1}개) / 시험 폴더 남음 {2} / 검색어 '{3}'" -f $h0.Count, $h9.Count, (Test-Path -LiteralPath $dir), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 다른 앱에서 저장을 여러 번 해도 · 우클릭 메뉴 뒤에도 전체 선택이 맨 아래까지 남고, 몇 개만 고른 선택도 재검색 뒤 그대로다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
