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

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) { if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" } }
function Skip([string]$msg) { Write-Host "  [건너뜀] $msg" }
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 맨 앞 창 '{2}' / 초점 '{3}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FgTitle(), [Drv]::FocusId())
}

$AE = [System.Windows.Automation.AutomationElement]
$TS = [System.Windows.Automation.TreeScope]
$CT = [System.Windows.Automation.ControlType]
function Cond($prop, $val) { return New-Object System.Windows.Automation.PropertyCondition($prop, $val) }
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer_sb_test'
$pid0 = $p.Id
$Q = @{ Few = 'sbchk_'; None = 'sbchk_zzz_none_0'; Tens = 'jpg file: >2MB'; Hund = 'thumb*'; Many = 'n' }

function Hist {
    for ($i = 0; $i -lt 10; $i++) {
        try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; $script:histOk = $true; return @($j.SearchHistory | Where-Object { $_ }) } catch { Start-Sleep -Milliseconds 200 }
    }
    $script:histOk = $false
    return @()
}
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function Bright($a) { return [int]$a[3] }
function RGB($a) { return '({0:N0},{1:N0},{2:N0})' -f $a[0], $a[1], $a[2] }

function Search([string]$q) {
    [void][Drv]::Fg($hwnd)
    if ([Drv]::FooterText() -match '개\s*결과|선택') { [void][Drv]::SetSearch(''); [Drv]::Wait(700) }
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000) { [Drv]::Wait(40); $t = [Drv]::FooterText(); if ($t -ne $prev -and $t -match '개\s*결과') { [Drv]::Wait(700); [Drv]::Init($hwnd); [void][Drv]::ScrollTop(); [Drv]::Wait(400); return $true } }
    return $false
}

function ScrollP { try { return ([System.Windows.Automation.ScrollPattern][Drv]::ListEl.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)).Current } catch { return $null } }
function FirstIdx { $s = ScrollP; $n = Cnt; if (-not $s -or $n -le 0) { return -1 }; $v = $n * $s.VerticalViewSize / 100.0; return [int][math]::Round($s.VerticalScrollPercent * ($n - $v) / 100.0) }

function RectLTRB($l, $t, $r, $b) { return New-Object System.Windows.Rect($l, $t, [math]::Max(0, $r - $l), [math]::Max(0, $b - $t)) }

function SBOf($lr) {
    $res = @{ Ok = $false; Thumb = $null; Why = '' }
    if ($lr.IsEmpty) { $res.Why = '목록 위치를 읽지 못함'; return $res }
    $a = [Mx]::Bar([int]$lr.Left, [int]$lr.Top, [int][math]::Ceiling($lr.Right), [int][math]::Ceiling($lr.Bottom), [Drv]::Scale)
    $sw = [int][math]::Ceiling(14 * [Drv]::Scale)
    $sx = [int][math]::Ceiling($lr.Right) - $sw
    $res.Strip = @($sx, [int]$lr.Top, $sw, [int]$lr.Height)
    if ($a[0] -eq 0) { $res.Ok = $true; $res.Why = "손잡이 색이 세로로 이어진 곳이 없음 (가장 긴 곳 {0}px)" -f $a[14]; return $res }
    $res.Bar = RectLTRB $a[1] $a[2] $a[3] $a[4]
    $res.Up = RectLTRB $a[1] $a[2] $a[3] ($a[2] + $a[13])
    $res.Dn = RectLTRB $a[1] ($a[4] - $a[13]) $a[3] $a[4]
    $res.TrackTop = $a[2] + $a[13]; $res.TrackBot = $a[4] - $a[13]
    $w = $a[3] - $a[1]; $wExp = 11 * [Drv]::Scale
    $inkUp = $a[10] -ge 0 -and $a[9] -gt $a[2] -and $a[10] -lt $res.TrackTop - 1
    $inkDn = $a[12] -ge 0 -and $a[11] -gt $res.TrackBot -and $a[12] -lt $a[4] - 1
    $res.Why = "스크롤바 x {0}~{1} (너비 {2}, 기대 {3:N0}) · y {4}~{5} / 손잡이 y {6}~{7} / ▲ 글자 y {8}~{9} (칸 {4}~{10}) / ▼ 글자 y {11}~{12} (칸 {13}~{5})" -f $a[1], $a[3], $w, $wExp, $a[2], $a[4], $a[6], $a[8], $(if ($a[10] -ge 0) { $a[9] } else { '없음' }), $a[10], $res.TrackTop, $(if ($a[12] -ge 0) { $a[11] } else { '없음' }), $a[12], $res.TrackBot
    if ([math]::Abs($w - $wExp) -gt 2) { return $res }
    if (-not ($inkUp -and $inkDn)) { return $res }
    if ($a[0] -eq 1) { $res.Thumb = RectLTRB $a[5] $a[6] $a[7] $a[8] }
    $res.Ok = $true
    return $res
}

function SB { return SBOf ([Drv]::RectOf('ResultsList')) }

function SBFail([string]$msg, $s) {
    $png = Join-Path $env:TEMP 'hdr_sb_strip.png'
    if ($s -and $s.Strip) { try { [Mx]::Save($s.Strip[0] - 40, $s.Strip[1], $s.Strip[2] + 40, $s.Strip[3], $png) } catch { } }
    Tool ("{0} / {1} / 화면 저장: {2}" -f $msg, $(if ($s) { $s.Why } else { '' }), $png)
}

function ParkAway { $r = [Drv]::RectOf('ResultsList'); [Mx]::Move([int]($r.Left + $r.Width * 0.4), [int]($r.Top + $r.Height * 0.5)); [Drv]::Wait(400) }
function Center($r) { return @([int]($r.Left + $r.Width / 2), [int]($r.Top + $r.Height / 2)) }
$exe = $p.Path
$PinN = 12
$bytes0 = [IO.File]::ReadAllBytes($cfg)
$bom = $bytes0.Length -ge 3 -and $bytes0[0] -eq 0xEF -and $bytes0[1] -eq 0xBB -and $bytes0[2] -eq 0xBF

function PinsNow { try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop; return ,@($j.PinnedSearches | Where-Object { $_ }) } catch { return $null } }
function Block([string]$raw, [string]$key) {
    $m = [regex]::Match($raw, '"' + $key + '"\s*:\s*(\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\]|null)')
    if ($m.Success) { return $m } else { return $null }
}

function OpenPopup {
    [void][Drv]::Fg($hwnd)
    [void][Drv]::SetText(''); [Drv]::Wait(400)
    [Drv]::ClickId('SearchBox'); [Drv]::Wait(800)
    for ($j = 0; $j -lt 10; $j++) {
        foreach ($hp in [Drv]::Popups($pid0, $hwnd)) { try { $el = $AE::FromHandle($hp).FindFirst($TS::Descendants, (Cond $AE::AutomationIdProperty 'HistoryList')); if ($el) { return $el } } catch { } }
        [Drv]::Wait(200)
    }
    return $null
}
function ClosePopup {
    for ($j = 0; $j -lt 4 -and [Drv]::HistoryOpen($pid0, $hwnd); $j++) {
        if ($j -lt 2) { [Drv]::Press(0x1B, $false) } else { [Drv]::ClickId('FooterText') }
        [Drv]::Wait(400)
    }
}
function PopupSP($lst) { try { return ([System.Windows.Automation.ScrollPattern]$lst.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)).Current } catch { return $null } }
function PopupScrollable($lst) { $sp = PopupSP $lst; return ($sp -and $sp.VerticallyScrollable) }

function ParkSearch { $r = [Drv]::RectOf('SearchBox'); [Mx]::Move([int]($r.Left + $r.Width * 0.5), [int]($r.Top + $r.Height / 2)) }

function PopupChecks($lst) {
    $lr = $lst.Current.BoundingRectangle
    ParkSearch; [Drv]::Wait(300)
    $ps = SBOf $lr
    if (-not $ps.Thumb) { SBFail '검색 기록 팝업 스크롤바의 손잡이를 찾지 못함' $ps; return }
    $pt = Inner $ps.Thumb 2
    $dT = [math]::Abs((Bright $pt) - (Bright $script:thumbNormal))
    $dW = [math]::Abs($ps.Bar.Width - $script:mainBarW)
    Mark ($dT -le 15 -and $dW -le 1) ("모양: 팝업 스크롤바 너비 {0:N0}px · 손잡이 {1} · ▲▼ 있음 / 결과 목록 너비 {2:N0}px · 손잡이 {3} (기대: 너비 차 1px 이내 · 손잡이 밝기 차 15 이내)" -f $ps.Bar.Width, (RGB $pt), $script:mainBarW, (RGB $script:thumbNormal))
    $c = Center $ps.Thumb
    [Mx]::Move($c[0], $c[1]); [Drv]::Wait(500)
    $hov = Inner $ps.Thumb 2
    [Mx]::Down(); [Drv]::Wait(400)
    $s2 = SBOf $lr
    $prs = if ($s2.Thumb) { Inner $s2.Thumb 2 } else { $null }
    $t0 = $ps.Thumb.Top; $p0 = (PopupSP $lst).VerticalScrollPercent
    $step = [int](10 * [Drv]::Scale)
    [Mx]::Move($c[0], $c[1] + $step); [Drv]::Wait(300)
    $s3 = SBOf $lr
    $p1 = (PopupSP $lst).VerticalScrollPercent
    [Mx]::Up(); [Drv]::Wait(300)
    if (-not $prs -or -not $s3.Thumb) { SBFail '팝업 손잡이를 누르는 동안 찾지 못함' $s3; return }
    Mark ((Bright $hov) -gt (Bright $pt) -and (Bright $prs) -gt (Bright $hov)) ("손잡이: 평소 {0} → 마우스 올림 {1} → 누름 {2} (기대: 차례로 밝아진다, 결과 목록과 같음)" -f (Bright $pt), (Bright $hov), (Bright $prs))
    $moved = [int]($s3.Thumb.Top - $t0)
    Mark ([math]::Abs($moved - $step) -le 3 -and $p1 -gt $p0) ("손잡이 끌기: 마우스 {0}px → 손잡이 {1}px · 팝업 스크롤 {2:N1}% → {3:N1}% (기대: 마우스만큼 따라오고 목록이 스크롤된다)" -f $step, $moved, $p0, $p1)
    $ps = SBOf $lr
    if ($ps.Dn) {
        $br = $ps.Dn
        ParkSearch; [Drv]::Wait(400)
        $n0 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
        $cc = Center $br
        [Mx]::Move($cc[0], $cc[1]); [Drv]::Wait(500)
        $n1 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
        [Mx]::Down(); [Drv]::Wait(250)
        $n2 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
        [Mx]::Up(); [Drv]::Wait(300)
        Mark ($n1 -gt $n0 + 15 -and $n2 -gt $n1 + 15) ("▼ 글자 가장 밝은 점: 평소 {0} → 마우스 올림 {1} → 누름 {2} (기대: 차례로 밝아진다)" -f $n0, $n1, $n2)
    }
}

function Relaunch([string]$pinsText) {
    [void][Drv]::Fg($hwnd)
    ClosePopup
    $nm = [Drv]::ExitByMenu($pid0, $hwnd)
    if ($null -eq $nm) { return '메뉴로 앱을 끄지 못함' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 200 }
    if (@(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count -gt 0) { return '앱이 60초 안에 꺼지지 않음' }
    $raw = [IO.File]::ReadAllText($cfg)
    $m = Block $raw 'PinnedSearches'
    if (-not $m) { $res = 'settings.json 에서 PinnedSearches 를 찾지 못함' }
    else {
        $raw = $raw.Substring(0, $m.Index) + $pinsText + $raw.Substring($m.Index + $m.Length)
        [IO.File]::WriteAllText($cfg, $raw, (New-Object Text.UTF8Encoding($bom)))
        $res = $null
    }
    Start-Process -FilePath $exe
    $w = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $w -and $sw.Elapsed.TotalSeconds -lt 60) { $w = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 -and [Drv]::Vis($_.MainWindowHandle) } | Select-Object -First 1; if (-not $w) { Start-Sleep -Milliseconds 200 } }
    if (-not $w) { return '다시 켠 앱 창이 뜨지 않음' }
    $script:hwnd = $w.MainWindowHandle
    $script:pid0 = $w.Id
    [Drv]::SetMain($script:hwnd)
    do { [Drv]::Init($script:hwnd); if ([Drv]::SearchEl -and [Drv]::Footer -and [Drv]::ListEl) { break }; Start-Sleep -Milliseconds 100 } while ($sw.Elapsed.TotalSeconds -lt 90)
    while (-not [Drv]::SearchEnabled() -and $sw.Elapsed.TotalSeconds -lt 150) { [Drv]::Wait(200) }
    [Drv]::Wait(1000)
    return $res
}

function Inner($r, [int]$pad) { return [Mx]::Avg([int]$r.Left + $pad, [int]$r.Top + $pad, [int]$r.Width - 2 * $pad, [int]$r.Height - 2 * $pad) }

function Cue {
    [void][Drv]::Fg($hwnd); [Drv]::Wait(300)
    try { [Drv]::El('HdrSize').SetFocus() } catch { }
    [Drv]::Wait(200)
    [Drv]::Press(0x09, $false); [Drv]::Wait(400)
    if ([Drv]::FocusId() -ne 'HdrDate') { try { [Drv]::El('HdrDate').SetFocus() } catch { }; [Drv]::Wait(200); [Mx]::ShiftTab(); [Drv]::Wait(300); [Drv]::Press(0x09, $false); [Drv]::Wait(400) }
    return [Drv]::FocusId() -eq 'HdrDate'
}

function DashCheck([string]$label) {
    if (-not (Cue)) { Tool "Tab 으로 '수정 날짜' 헤더에 포커스를 주지 못함 ($label)"; return }
    [Drv]::Park(); [Drv]::Wait(500)
    $r = [Drv]::RectOf('HdrDate')
    $b = [Mx]::DashBox([int]$r.Left, [int]$r.Top, [int][math]::Ceiling($r.Right), [int][math]::Ceiling($r.Bottom), 8)
    if ($b[0] -lt 20) { Mark $false ("{0}: 점선을 찾지 못함 (점 {1}개)" -f $label, $b[0]); return }
    $inside = $b[1] -ge [int]$r.Left -and $b[2] -ge [int]$r.Top -and $b[3] -le [int][math]::Ceiling($r.Right) - 1 -and $b[4] -le [int][math]::Ceiling($r.Bottom) - 1
    $wide = ($b[3] - $b[1]) -ge $r.Width * 0.7
    $sb = SB
    Mark ($inside -and $wide) ("{0}: 점선 범위 x {1}~{2} · y {3}~{4} / 헤더 칸 x {5:N0}~{6:N0} · y {7:N0}~{8:N0} / 스크롤바 {9} (기대: 점선이 칸 안에 들어가고 칸 너비의 70% 이상)" -f $label, $b[1], $b[3], $b[2], $b[4], $r.Left, ($r.Right - 1), $r.Top, ($r.Bottom - 1), $(if ($sb.Ok -and $sb.Thumb) { '있음' } else { '없음' }))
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


function Offs {
    $c = @(Cells)
    if ($c.Count -eq 0) { return $null }
    $o = [ordered]@{}
    foreach ($k in 'Drive', 'Name', 'Path', 'Size', 'Date') { $o[$k] = [int]($c[0].($k + 'L') - [Drv]::RectOf("Hdr$k").Left) }
    return $o
}

">>> 앱을 켜 둔다 (최대화하지 않은 상태). 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 3분). 창을 한 번 최대화했다가 되돌린다"
">>> $dir 에 시험 파일 4개를 만들고, '$($Q.Few)' · '$($Q.None)' · '$($Q.Tens)' · '$($Q.Hund)' · '$($Q.Many)' 로 검색해 스크롤바를 재 본다"
">>> [12] 검색 기록 팝업에 스크롤바가 없으면, 앱을 메뉴로 껐다 켜며 settings.json 의 고정 목록에 시험 항목 $PinN 개를 잠시 넣는다 (끝나면 처음 값으로 되돌린다)"
">>> 끝나면 시험 폴더를 지우고, 기록에 새로 들어간 검색어를 지우고, 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if ([Mx]::Zoomed($hwnd)) { "창이 최대화되어 있음 → 이전 크기로 되돌린 뒤 다시 실행"; return }
$q0 = [Drv]::GetSearch()
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$newQ = @($Q.Few, $Q.Tens, $Q.Hund, $Q.Many | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
1..4 | ForEach-Object { [IO.File]::WriteAllText((Join-Path $dir "$($Q.Few)$_.txt"), 'x') }
$ok = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 20 -and -not $ok) { if ((Search $Q.Few) -and (Cnt) -eq 4) { $ok = $true } else { [Drv]::Wait(800) } }
if (-not $ok) { Tool "시험 파일 4개가 20초 안에 검색에 나오지 않음 ($(Cnt)개)" }

$N = @{}
if ($script:tool -eq 0) {
    ""
    "[1] 결과 수에 따라 손잡이 길이가 달라지고, 최소 크기 이상이며, 스크롤할 것이 없으면 손잡이가 없다"
    $len = @{}
    foreach ($k in 'Few', 'Tens', 'Hund', 'Many') {
        if (-not (Search $Q[$k])) { Tool "'$($Q[$k])' 로 검색하지 못함"; break }
        $N[$k] = Cnt
        ParkAway
        $s = SB
        $v = (ScrollP).VerticalViewSize
        if ($k -eq 'Few') {
            if (-not $s.Ok) { SBFail "'$($Q[$k])' 결과에서 스크롤바 모양을 읽지 못함" $s; break }
        }
        elseif (-not $s.Thumb) { SBFail "'$($Q[$k])' ($($N[$k])개, 보이는 비율 $([math]::Round($v, 1))%) 에서 손잡이를 찾지 못함" $s; break }
        $th = if ($s.Thumb) { $s.Thumb.Height } else { 0 }
        $tr = if ($s.Thumb) { $s.TrackBot - $s.TrackTop } else { 0 }
        $len[$k] = @{ T = $th; R = $(if ($tr -gt 0) { $th / $tr } else { 0 }); V = $v; Tr = $tr }
        "    '{0}' {1:N0}개: 손잡이 {2:N0}px / 트랙 {3:N0}px = {4:P0} (보이는 비율 {5:N1}%)" -f $Q[$k], $N[$k], $th, $tr, $len[$k].R, $v
    }
    if ($script:tool -eq 0) {
        Mark ($len.Few.T -le 1 -and $len.Few.V -ge 99.9) ("'{0}' {1}개 (보이는 비율 {2:N1}%, 스크롤할 것 없음): 손잡이 {3:N0}px (기대: 보이지 않음)" -f $Q.Few, $N.Few, $len.Few.V, $len.Few.T)
        $minPx = 26 * [Drv]::Scale
        Mark ($len.Tens.R -ge $len.Hund.R -and $len.Hund.R -gt $len.Many.R) ("손잡이 비율: 수십 건 {0:P0} ≥ 수백 건 {1:P0} > 수십만 건 {2:P0} (기대: 결과가 많을수록 짧아진다 · 체크리스트 기준 수십 건 절반 이상 / 수백 건 1/3 정도 / 수천 건 이상 최소 크기)" -f $len.Tens.R, $len.Hund.R, $len.Many.R)
        Mark ($len.Many.T -ge $minPx - 2 -and $len.Many.T -le $minPx + 6) ("'{0}' {1:N0}개: 손잡이 {2:N0}px (기대: 최소 크기 약 26px × 배율 {3} = {4:N0}px)" -f $Q.Many, $N.Many, $len.Many.T, [Drv]::Scale, $minPx)
    }
}

if ($script:tool -eq 0) {
    ""
    "[2] 스크롤바가 앱의 다크 색상과 어울린다"
    [void](Search $Q.Many)
    ParkAway
    $s = SB
    if (-not $s.Thumb) { SBFail '스크롤바 손잡이를 찾지 못함' $s }
    else {
        $trackY = [int]($s.Thumb.Bottom + ($s.TrackBot - $s.Thumb.Bottom) / 2)
        $ta = [Mx]::Avg([int]($s.Bar.Left + 2), $trackY - 3, [int]($s.Bar.Width - 4), 6)
        $tha = Inner $s.Thumb 2
        $la = [Mx]::Avg([int]([Drv]::RectOf('ResultsList').Left + 40), [int]([Drv]::RectOf('ResultsList').Top + 3), 20, 4)
        Mark ((Bright $ta) -lt 100 -and (Bright $tha) -lt 170) ("트랙 {0} 밝기 {1} · 손잡이 {2} 밝기 {3} · 목록 바탕 {4} (기대: 트랙 100 미만 · 손잡이 170 미만, 밝은 기본 스크롤바는 트랙 약 240)" -f (RGB $ta), (Bright $ta), (RGB $tha), (Bright $tha), (RGB $la))
        $script:thumbNormal = $tha; $script:trackColor = $ta; $script:mainBarW = $s.Bar.Width

        ""
        "[3] 손잡이 · ▲▼ 에 마우스를 올리면 밝아지고, 누르면 더 밝아진다"
        $c = Center $s.Thumb
        [Mx]::Move($c[0], $c[1]); [Drv]::Wait(500)
        $hov = Inner $s.Thumb 2
        [Mx]::Down(); [Drv]::Wait(400)
        $s2 = SB
        $prs = if ($s2.Thumb) { Inner $s2.Thumb 2 } else { $null }
        [Mx]::Up(); [Drv]::Wait(300)
        if (-not $prs) { SBFail '손잡이를 찾지 못함 (누르는 중)' $s2 }
        else { Mark ((Bright $hov) -gt (Bright $tha) -and (Bright $prs) -gt (Bright $hov)) ("손잡이: 평소 {0} → 마우스 올림 {1} → 누름 {2} (기대: 차례로 밝아진다)" -f (Bright $tha), (Bright $hov), (Bright $prs)) }
        foreach ($bk in 'Up', 'Dn') {
            $br = $s.($bk)
            ParkAway
            $n0 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
            $c = Center $br
            [Mx]::Move($c[0], $c[1]); [Drv]::Wait(500)
            $n1 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
            [Mx]::Down(); [Drv]::Wait(250)
            $n2 = [int][Mx]::MaxB([int]$br.Left, [int]$br.Top, [int]$br.Width, [int]$br.Height)
            [Mx]::Up(); [Drv]::Wait(300)
            Mark ($n1 -gt $n0 + 15 -and $n2 -gt $n1 + 15) ("{0} 글자 가장 밝은 점: 평소 {1} → 마우스 올림 {2} → 누름 {3} (기대: 차례로 밝아진다, 앱 색 약 123 → 176 → 233)" -f $(if ($bk -eq 'Up') { '▲' } else { '▼' }), $n0, $n1, $n2)
        }
        [void][Drv]::ScrollTop(); ParkAway
    }
}

function SBT([string]$what) { $s = SB; if (-not $s.Thumb) { SBFail "손잡이를 찾지 못함 ($what)" $s; return $null }; return $s }

if ($script:tool -eq 0) {
    ""
    "[4] 손잡이를 끌면 마우스를 따라오고 목록이 실시간으로 스크롤된다 ('$($Q.Hund)')"
    [void](Search $Q.Hund)
    ParkAway
    $s = SBT '끌기 전'
    if ($s) {
        $c = Center $s.Thumb
        $t0 = $s.Thumb.Top
        [Mx]::Move($c[0], $c[1]); [Drv]::Wait(200); [Mx]::Down(); [Drv]::Wait(150)
        $steps = @(); $step = [int](15 * [Drv]::Scale)
        for ($i = 1; $i -le 5; $i++) {
            [Mx]::Move($c[0], $c[1] + $step * $i); [Drv]::Wait(250)
            $ss = SBT "끄는 중 $i"
            if (-not $ss) { break }
            $steps += [pscustomobject]@{ D = $step * $i; T = [int]($ss.Thumb.Top - $t0); P = (ScrollP).VerticalScrollPercent }
        }
        [Mx]::Up(); [Drv]::Wait(300)
        if ($steps.Count -eq 5) {
            $follow = @($steps | Where-Object { [math]::Abs($_.T - $_.D) -gt 3 }).Count -eq 0
            $mono = $true; for ($i = 1; $i -lt $steps.Count; $i++) { if ($steps[$i].P -le $steps[$i - 1].P) { $mono = $false } }
            Mark ($follow -and $mono -and $steps[0].P -gt 0) ("끄는 동안 (마우스 이동 px → 손잡이 이동 px · 스크롤 %): {0} (기대: 손잡이가 마우스만큼 움직이고, 놓기 전에도 스크롤이 계속 늘어난다)" -f (($steps | ForEach-Object { '{0}→{1} · {2:N1}%' -f $_.D, $_.T, $_.P }) -join ' / '))
        }
    }
}

if ($script:tool -eq 0) {
    ""
    "[5] 트랙(빈 곳)을 한 번 클릭하면 한 페이지 이동"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400); ParkAway
    $s = SBT '트랙 클릭 전'
    if ($s) {
        $f0 = FirstIdx
        $y = [int]($s.Thumb.Bottom + 10 * [Drv]::Scale)
        $x = [int]($s.Bar.Left + $s.Bar.Width / 2)
        [Mx]::Move($x, $y); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(60); [Mx]::Up(); [Drv]::Wait(600)
        $f1 = FirstIdx
        $page = [int]((Cnt) * (ScrollP).VerticalViewSize / 100.0)
        Mark ([math]::Abs(($f1 - $f0) - $page) -le 2) ("트랙 한 번 클릭 → 맨 위 행 {0} → {1} (이동 {2}줄, 한 페이지 = 보이는 줄 {3}) (기대: 한 페이지)" -f $f0, $f1, ($f1 - $f0), $page)
    }
}

if ($script:tool -eq 0) {
    ""
    "[6] 트랙을 누르고 있으면 누른 지점까지 이동하다가 멈춘다"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400); ParkAway
    $s = SBT '트랙 누르기 전'
    if ($s) {
        $x = [int]($s.Bar.Left + $s.Bar.Width / 2)
        $y = [int]($s.TrackTop + ($s.TrackBot - $s.TrackTop) * 0.7)
        [Mx]::Move($x, $y); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(4000)
        $s2 = SBT '트랙 누르는 중'
        [Mx]::Up(); [Drv]::Wait(500)
        $s3 = if ($s2) { SBT '트랙 놓은 뒤' } else { $null }
        if ($s2 -and $s3) {
            $contains = $s2.Thumb.Top -le $y + 2 -and $s2.Thumb.Bottom -ge $y - 2
            $notEnd = $s2.Thumb.Bottom -lt $s.TrackBot - 3
            $still = [math]::Abs($s3.Thumb.Top - $s2.Thumb.Top) -le 1
            Mark ($contains -and $notEnd -and $still) ("트랙 {0:P0} 지점(y={1}) 4초 누름 → 손잡이 y {2:N0}~{3:N0} (트랙 끝 {4:N0}) · 놓은 뒤 그대로 {5} (기대: 손잡이가 누른 지점을 덮고, 끝까지 가지 않는다)" -f 0.7, $y, $s2.Thumb.Top, $s2.Thumb.Bottom, $s.TrackBot, $(if ($still) { '예' } else { '아니오' }))
        }
    }
}

if ($script:tool -eq 0) {
    ""
    "[7] ▼ 를 클릭하면 한 줄씩, 누르고 있으면 계속 이동"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400); ParkAway
    $s = SBT '▼ 누르기 전'
    if ($s) {
        $c = Center $s.Dn
        $f0 = FirstIdx
        [Mx]::Move($c[0], $c[1]); [Drv]::Wait(150); [Mx]::Down(); [Drv]::Wait(60); [Mx]::Up(); [Drv]::Wait(500)
        $f1 = FirstIdx
        [Mx]::Down(); [Drv]::Wait(2000); [Mx]::Up(); [Drv]::Wait(300)
        $f2 = FirstIdx
        [Drv]::Wait(800)
        $f3 = FirstIdx
        Mark (($f1 - $f0) -ge 1 -and ($f1 - $f0) -le 3 -and ($f2 - $f1) -ge 5 -and $f3 -eq $f2) ("▼ 한 번 클릭 → 맨 위 행 {0} → {1} / 2초 누름 → {2} / 놓은 뒤 {3} (기대: 한 번에 1줄 안팎 · 누르는 동안 계속 · 놓으면 멈춤)" -f $f0, $f1, $f2, $f3)
    }
    ParkAway
}

function ThumbAt([string]$what) {
    $s = SBT $what; $sp = ScrollP
    if (-not $s -or -not $sp) { return $null }
    $exp = $s.TrackTop + ($s.TrackBot - $s.TrackTop - $s.Thumb.Height) * $sp.VerticalScrollPercent / 100.0
    return @([int]$s.Thumb.Top, [int]$exp, $sp.VerticalScrollPercent)
}

if ($script:tool -eq 0) {
    ""
    "[8] 휠 · 키보드로 스크롤해도 손잡이가 맞는 위치로 따라온다"
    [void][Drv]::ScrollTop(); [Drv]::Wait(400)
    ParkAway
    for ($i = 0; $i -lt 5; $i++) { [Mx]::Wheel(-120); [Drv]::Wait(80) }
    [Drv]::Wait(500)
    $w = ThumbAt '휠 뒤'
    if ($w) {
        [Drv]::ClickSlot(2, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Press(0x22, $false); [Drv]::Wait(300); [Drv]::Press(0x22, $false); [Drv]::Wait(500)
        ParkAway
        $k1 = ThumbAt 'PageDown 뒤'
        [Drv]::Press(0x21, $false); [Drv]::Wait(300); [Drv]::Press(0x26, $false); [Drv]::Wait(500)
        ParkAway
        $k2 = if ($k1) { ThumbAt 'PageUp · ↑ 뒤' } else { $null }
        if ($k1 -and $k2) {
            $okW = [math]::Abs($w[0] - $w[1]) -le 3 -and $w[2] -gt 0
            $okK = [math]::Abs($k1[0] - $k1[1]) -le 3 -and [math]::Abs($k2[0] - $k2[1]) -le 3 -and $k1[2] -gt $w[2]
            Mark ($okW -and $okK) ("손잡이 위 끝 (실제 / 스크롤 위치로 계산한 자리): 휠 5번 {0} / {1} ({2:N1}%) · PageDown 2번 {3} / {4} ({5:N1}%) · PageUp + ↑ {6} / {7} ({8:N1}%) (기대: 차이 3px 이내)" -f $w[0], $w[1], $w[2], $k1[0], $k1[1], $k1[2], $k2[0], $k2[1], $k2[2])
        }
        [Drv]::Press(0x1B, $false); [Drv]::Wait(400)
    }
}

if ($script:tool -eq 0) {
    ""
    "[9] 맨 위 · 맨 아래에서 손잡이가 트랙 끝에 정확히 닿는다"
    [void][Drv]::ScrollTop(); [Drv]::Wait(500); ParkAway
    $s = SBT '맨 위'
    if ($s) {
        $gTop = $s.Thumb.Top - $s.TrackTop
        [void][Drv]::ScrollTo(100); [Drv]::Wait(600)
        $s = SBT '맨 아래'
        if ($s) {
            $gBot = $s.TrackBot - $s.Thumb.Bottom
            Mark ([math]::Abs($gTop) -le 1 -and [math]::Abs($gBot) -le 1) ("맨 위: 손잡이와 트랙 위 끝 틈 {0:N0}px · 맨 아래: 손잡이와 트랙 아래 끝 틈 {1:N0}px (기대: 1px 이내) / {2}" -f $gTop, $gBot, $s.Why)
        }
    }
    [void][Drv]::ScrollTop()
}

if ($script:tool -eq 0) {
    ""
    "[10] 스크롤바가 나타나고 사라져도 헤더와 데이터 열이 어긋나지 않는다"
    [void](Search $Q.Few); ParkAway; $o1 = Offs; $t1 = SB; $sb1 = $t1.Thumb
    [void](Search $Q.Hund); ParkAway; $o2 = Offs; $t2 = SB; $sb2 = $t2.Thumb
    if (-not $o1 -or -not $o2) { Tool '행 글자 위치를 읽지 못함' }
    elseif (-not $t1.Ok) { SBFail "'$($Q.Few)' 에서 스크롤바 모양을 읽지 못함" $t1 }
    elseif (-not $sb2) { SBFail "'$($Q.Hund)' 에서 손잡이를 찾지 못함" $t2 }
    else {
        $bad = @('Drive', 'Name', 'Path', 'Size', 'Date' | Where-Object { [math]::Abs($o1[$_] - $o2[$_]) -gt 2 })
        Mark ($bad.Count -eq 0 -and -not $sb1 -and $sb2) ("행 글자 - 머리글 (DRV / 이름 / 경로 / 크기 / 수정 날짜): 스크롤바 없음 {0} · 있음 {1} (기대: 같다)" -f (($o1.Values) -join ' / '), (($o2.Values) -join ' / '))
    }

    ""
    "[11] Tab 으로 '수정 날짜' 헤더 포커스 → 점선이 칸 안에 들어간다 (결과 없음 · 적음 · 많음 · 최대화)"
    foreach ($k in 'None', 'Few', 'Many') {
        [void](Search $Q[$k])
        DashCheck ("{0} ('{1}', {2}개)" -f $(switch ($k) { 'None' { '결과 없음' } 'Few' { '결과 적음' } 'Many' { '결과 많음' } }), $Q[$k], (Cnt))
    }
    [Mx]::Show($hwnd, 3); [Drv]::Wait(1500); [Drv]::Init($hwnd)
    foreach ($k in 'None', 'Few', 'Many') {
        [void](Search $Q[$k])
        DashCheck ("최대화 · {0} ('{1}', {2}개)" -f $(switch ($k) { 'None' { '결과 없음' } 'Few' { '결과 적음' } 'Many' { '결과 많음' } }), $Q[$k], (Cnt))
    }
    [Mx]::Show($hwnd, 9); [Drv]::Wait(1500); [Drv]::Init($hwnd)
}

if ($script:tool -eq 0) {
    ""
    "[12] 검색 기록 팝업의 스크롤바도 같은 모양 · 동작이다"
    $lst = OpenPopup
    if (-not $lst) { Tool '검색 기록 팝업을 열지 못함' }
    elseif (-not (PopupScrollable $lst)) {
        ClosePopup
        $pins0 = PinsNow
        $raw0 = [IO.File]::ReadAllText($cfg)
        $mP0 = Block $raw0 'PinnedSearches'
        if ($null -eq $pins0 -or -not $mP0) { Tool 'settings.json 에서 고정 목록을 읽지 못해 팝업 확인을 하지 않음' }
        else {
            "    팝업에 스크롤바가 생기도록, 앱을 메뉴로 끄고 settings.json 의 고정 목록에 시험 항목 $PinN 개를 넣은 뒤 다시 켠다"
            $inj = @($pins0) + @(1..$PinN | ForEach-Object { 'sbchk_pin{0:D2}' -f $_ })
            $e = Relaunch ('"PinnedSearches": ' + (ConvertTo-Json -InputObject ([string[]]$inj) -Compress))
            if ($e) { Tool $e }
            else {
                $lst = OpenPopup
                if (-not $lst) { Tool '다시 켠 뒤 검색 기록 팝업을 열지 못함' }
                elseif (-not (PopupScrollable $lst)) { Tool "고정 $($inj.Count)개를 넣어도 팝업에 스크롤할 것이 없음" }
                else { PopupChecks $lst }
                ClosePopup
            }
            "    고정 목록을 처음 값으로 되돌린다 (앱을 메뉴로 끄고 다시 켠다)"
            $e = Relaunch $mP0.Value
            if ($e) { Tool "$e → settings.json 의 고정 목록을 손으로 확인한다 (처음: $(($pins0 | ForEach-Object { "'$_'" }) -join ' · '))" }
            $pinsEnd = PinsNow
            Mark ($null -ne $pinsEnd -and (@($pinsEnd) -join '|') -eq (@($pins0) -join '|')) ("고정 목록이 처음과 같다 ({0}개 → {1}개)" -f @($pins0).Count, $(if ($null -eq $pinsEnd) { '읽지 못함' } else { @($pinsEnd).Count }))
        }
    }
    else { PopupChecks $lst; ClosePopup }
}

""
"[정리] 시험 폴더 지우기 · 창 크기 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
[Mx]::Up()
if ([Mx]::Zoomed($hwnd)) { [Mx]::Show($hwnd, 9); [Drv]::Wait(1000) }
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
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
$h9 = Hist
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|')) ("검색 기록이 처음과 같다 ({0}→{1}개) / 시험 폴더 남음 {2} / 최대화 {3} / 검색어 '{4}'" -f $h0.Count, $h9.Count, (Test-Path -LiteralPath $dir), [Mx]::Zoomed($hwnd), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 스크롤바의 색 · 손잡이 길이 · 끌기 · 트랙 · ▲▼ · 휠/키보드 · 끝 위치 · 열 정렬 · 헤더 점선이 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
