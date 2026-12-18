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
$dir = 'D:\HdrTracer_search_test'
$script:h = $hwnd
$script:pidNow = $p.Id
$pinChar = [char]::ConvertFromUtf32(0x1F4CC)

function Cfg { try { return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null } }
function Hist { $j = Cfg; if ($j) { return @($j.SearchHistory) } else { return @() } }
function Pins { $j = Cfg; if ($j) { return @($j.PinnedSearches) } else { return @() } }
function Procs { return @(Get-Process HdrTracer -ErrorAction SilentlyContinue) }
function Wins { return @(Procs | Where-Object { $_.MainWindowHandle -ne 0 -and [Drv]::Vis($_.MainWindowHandle) }) }
function Cnt { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s*개\s*결과') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }
function Ms { $t = [Drv]::FooterText(); if ($t -match '\(([\d,]+)\s*ms\)') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }

function Attach([IntPtr]$hw) {
    $script:h = $hw
    [Drv]::SetMain($hw)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { [Drv]::Init($hw); if ([Drv]::SearchEl -and [Drv]::Footer) { return $true }; Start-Sleep -Milliseconds 50 } while ($sw.ElapsedMilliseconds -lt 10000)
    return $false
}

function WaitFooter([string]$prev, $ids0 = $null) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000) {
        [Drv]::Wait(40)
        $t = [Drv]::FooterText()
        if ($t -match '개\s*결과' -and ($t -ne $prev -or ($null -ne $ids0 -and [Drv]::Ids() -ne $ids0))) { [Drv]::Wait(300); return $true }
    }
    return $false
}

function Clear0 {
    if ([Drv]::FooterText() -match '개\s*결과') { [void][Drv]::SetSearch(''); [Drv]::Wait(700) }
}

function Search([string]$q) {
    [void][Drv]::Fg($script:h)
    Clear0
    $prev = [Drv]::FooterText()
    if (-not [Drv]::SetSearch($q)) { return $false }
    return (WaitFooter $prev)
}

function Expect([string]$q, [int]$want, [string]$what) {
    if (-not (Search $q)) { Tool "'$q' 로 검색하지 못함"; return }
    $n = Cnt
    Mark ($n -eq $want) ("{0}: '{1}' → {2}개 ({3}ms) (기대: {4}개)" -f $what, $q, $n, (Ms), $want)
}

function HistItems {
    $res = @()
    foreach ($hp in [Drv]::Popups($script:pidNow, $script:h)) {
        try {
            $list = [System.Windows.Automation.AutomationElement]::FromHandle($hp).FindFirst([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'HistoryList')))
            if (-not $list) { continue }
            $items = $list.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)))
            foreach ($it in $items) {
                $texts = $it.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Text)))
                $raw = ''
                foreach ($t in $texts) { $n = $t.Current.Name; if ($n -and $n.Length -gt $raw.Length) { $raw = $n } }
                $res += [pscustomobject]@{ Top = $it.Current.BoundingRectangle.Top; Raw = $raw; Pinned = $raw.StartsWith($pinChar); Text = ($raw -replace ('^' + [regex]::Escape($pinChar) + '\s*'), '').Trim() }
            }
        } catch { }
    }
    return @($res | Sort-Object Top)
}

function OpenHist {
    [void][Drv]::Fg($script:h)
    [void][Drv]::SetText(''); [Drv]::Wait(400)
    if (-not [Drv]::HistoryOpen($script:pidNow, $script:h)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(700) }
    return [Drv]::HistoryOpen($script:pidNow, $script:h)
}

function RowOf([string]$text) {
    for ($k = 0; $k -lt 10; $k++) { $r = [Drv]::HistoryRow($script:pidNow, $script:h, $text); if ($r) { return $r }; [Drv]::Wait(200) }
    return $null
}

function CloseHist { if ([Drv]::HistoryOpen($script:pidNow, $script:h)) { [Drv]::Press(0x1B, $false); [Drv]::Wait(400) } }

function ClickPath([string[]]$names) {
    [void][Drv]::Fg($script:h)
    $b = [Drv]::El('MenuDropdownButton')
    if (-not $b) { return '메뉴 버튼을 찾지 못함' }
    try { ([System.Windows.Automation.InvokePattern]$b.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern)).Invoke() } catch { [Drv]::ClickId('MenuDropdownButton') }
    [Drv]::Wait(500)
    foreach ($nm in $names) {
        $hit = $null
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not $hit -and $sw.ElapsedMilliseconds -lt 3000) {
            foreach ($hp in [Drv]::Popups($script:pidNow, $script:h)) {
                try {
                    $all = [System.Windows.Automation.AutomationElement]::FromHandle($hp).FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::MenuItem)))
                    foreach ($e in $all) { if ($e.Current.Name -eq $nm -and -not $e.Current.BoundingRectangle.IsEmpty -and -not $e.Current.IsOffscreen) { if (-not $hit -or $e.Current.BoundingRectangle.Left -gt $hit.Current.BoundingRectangle.Left) { $hit = $e } } }
                } catch { }
            }
            if (-not $hit) { [Drv]::Wait(100) }
        }
        if (-not $hit) { [Drv]::Press(0x1B, $false); [Drv]::Press(0x1B, $false); [Drv]::Press(0x1B, $false); return "메뉴에서 '$nm' 을 찾지 못함" }
        $r = $hit.Current.BoundingRectangle
        [Drv]::LeftAt([int]($r.Left + $r.Width / 2), [int]($r.Top + $r.Height / 2))
        [Drv]::Wait(500)
    }
    return $null
}

function Block([string]$raw, [string]$key) {
    $m = [regex]::Match($raw, '"' + $key + '"\s*:\s*(\[(?:[^\]"]|"(?:[^"\\]|\\.)*")*\]|null)')
    if ($m.Success) { return $m } else { return $null }
}
function Scalar([string]$raw, [string]$key) {
    $m = [regex]::Match($raw, '"' + $key + '"\s*:\s*("(?:[^"\\]|\\.)*"|null)')
    if ($m.Success) { return $m } else { return $null }
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 3분)"
">>> $dir 에 시험 파일을 만들고 hdrtsq 로 시작하는 검색어로 확인한다. 검색 기록 · 고정이 바뀐다"
">>> 끝나면 앱을 메뉴의 종료로 끈 뒤 settings.json 의 검색 기록 · 고정 · 마지막 검색어만 처음 값으로 되돌리고 다시 켠다"
Read-Host "준비됐으면 Enter"
[void](Attach $hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer) { "검색창 · 하단을 찾지 못함"; return }
$bytes0 = [IO.File]::ReadAllBytes($cfg)
$bom = $bytes0.Length -ge 3 -and $bytes0[0] -eq 0xEF -and $bytes0[1] -eq 0xBB -and $bytes0[2] -eq 0xBF
$raw0 = [IO.File]::ReadAllText($cfg)
$bH = Block $raw0 'SearchHistory'; $bP = Block $raw0 'PinnedSearches'; $bL = Scalar $raw0 'LastSearchQuery'
if (-not $bH -or -not $bP) { "settings.json 에서 SearchHistory · PinnedSearches 를 찾지 못함 → 되돌릴 수 없어 시작하지 않는다"; return }
$h0 = Hist; $pins0 = Pins
$q0 = [Drv]::GetSearch()
"검색어 '$q0' / 검색 기록 $($h0.Count)개 / 고정 $($pins0.Count)개 ($($pins0 -join ', '))"

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
$files = @('hdrtsqname_test.txt', '가을hdrtsq_1.jpg', '가을hdrtsq_12.jpg', '늦가을hdrtsq_1.jpg', '가을hdrtsq_1.png', '앱hdrtsq_확인_체크리스트.txt', '앱hdrtsq_확인_체크리스트_옛.txt', '새앱hdrtsq_확인_체크리스트.txt', 'hdrtsqthumb1.png', 'hdrtsqthumb2.jpg', 'xhdrtsqthumb.png', 'a.hdrtsqx', 'b.hdrtsqx', 'c.hdrtsqy', 'hdrtsqkind_f.txt', 'hdrtsqpin_a.txt', 'hdrtsqpin_b.txt', 'hdrtsqpin_c.txt')
foreach ($f in $files) { [IO.File]::WriteAllText((Join-Path $dir $f), 'x') }
[IO.Directory]::CreateDirectory((Join-Path $dir 'hdrtsqkind_d')) | Out-Null
foreach ($c in @(@('hdrtsqcmb_big.png', 3000000), @('hdrtsqcmb_small.png', 1000))) { $fs = [IO.File]::Create((Join-Path $dir $c[0])); $fs.SetLength($c[1]); $fs.Close() }
[IO.Directory]::CreateDirectory((Join-Path $dir 'hdrtsqcmb_dir.png')) | Out-Null
$cmbIn = Join-Path $dir 'cmbsub'
[IO.Directory]::CreateDirectory((Join-Path $cmbIn 'hdrtsqcmb_photos')) | Out-Null
[IO.File]::WriteAllText((Join-Path $cmbIn 'hdrtsqcmb_photos.txt'), 'x')
[IO.Directory]::CreateDirectory((Join-Path (Join-Path $dir 'cmbother') 'hdrtsqcmb_photos')) | Out-Null
$total = $files.Count + 1 + 6
"시험 파일 $($files.Count)개 · 폴더 1개 만듦"
$ok = $false
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 30) { if ((Search 'hdrtsq') -and (Cnt) -eq $total) { $ok = $true; break }; [Drv]::Wait(1000) }
if (-not $ok) { Tool "시험 파일이 30초 안에 검색에 다 나오지 않음 ('hdrtsq' → $(Cnt)개, 기대 $total)" }

if ($script:tool -eq 0) {
    ""
    "[1] 이름 검색 (Enter · 검색 버튼) / 확장자 / 속도 / 0건"
    Expect 'hdrtsqname' 1 'Enter'
    Clear0
    [void][Drv]::Fg($script:h)
    $prev = [Drv]::FooterText()
    [void][Drv]::SetText('hdrtsqname'); [Drv]::Wait(200)
    [Drv]::ClickId('SearchButton')
    if (WaitFooter $prev) { Mark ((Cnt) -eq 1) ("검색 버튼: 'hdrtsqname' → {0}개 (기대: 1개)" -f (Cnt)) } else { Mark $false '검색 버튼을 눌러도 결과가 나오지 않음' }
    Expect '*.hdrtsqx' 2 '확장자 하나'
    Expect '*.hdrtsqx *.hdrtsqy' 3 '확장자 여러 개'
    if (Search '*.png') { $np = Cnt; $mp = Ms; Mark ($np -gt 0 -and $mp -lt 1000) ("'*.png' → {0:N0}개 ({1}ms) (기대: 1개 이상 · 1,000ms 미만)" -f $np, $mp) } else { Tool "'*.png' 로 검색하지 못함" }
    if (Search '*.jpg *.png') { $nj = Cnt; Mark ($nj -ge $np) ("'*.jpg *.png' → {0:N0}개 ({1}ms) (기대: '*.png' {2:N0}개 이상)" -f $nj, (Ms), $np) } else { Tool "'*.jpg *.png' 로 검색하지 못함" }
    if (Search 'n') { $nn = Cnt; $mn = Ms; Mark ($nn -ge 100000 -and $mn -lt 1000) ("'n' → {0:N0}개 ({1}ms) (기대: 수십만 건 · 1,000ms 미만)" -f $nn, $mn) } else { Tool "'n' 로 검색하지 못함" }
    if (Search 'hdrtsqzzz_none_0') {
        $n0 = Cnt
        $hint = [Drv]::El('EmptyHintTitle')
        $ht = $null; if ($hint) { try { $ht = $hint.Current.Name } catch { } }
        $alive = [Drv]::Answers($script:h, 3000)
        Mark ($n0 -eq 0 -and $alive) ("0건: 'hdrtsqzzz_none_0' → {0}개 · 앱 응답 {1} (기대: 0개 · 예)" -f $n0, $(if ($alive) { '예' } else { '아니오' }))
        Mark ([bool]$ht -and [Drv]::Shown('EmptyHintTitle')) ("0건 안내: '{0}' (기대: 결과가 없다는 안내가 보인다)" -f $ht)
    } else { Tool "'hdrtsqzzz_none_0' 로 검색하지 못함" }

    ""
    "[2] 타이핑 중에는 검색하지 않는다"
    Search 'hdrtsqname' | Out-Null
    [void][Drv]::Fg($script:h)
    $f1 = [Drv]::FooterText()
    [void][Drv]::SetText('hdrtsqthumb'); [Drv]::Wait(2500)
    $f2 = [Drv]::FooterText()
    Mark ($f1 -eq $f2 -and (Hist) -notcontains 'hdrtsqthumb') ("Enter 없이 'hdrtsqthumb' 입력 → 2.5초 뒤 하단 '{0}' (입력 전 '{1}') / 기록에 들어감 {2} (기대: 그대로 / 아니오)" -f $f2, $f1, $(if ((Hist) -contains 'hdrtsqthumb') { '예' } else { '아니오' }))

    ""
    "[3] 와일드카드"
    Expect '가을hdrtsq_*.jpg' 2 '* (늦가을hdrtsq_1.jpg 는 안 나와야 한다)'
    Expect '가을hdrtsq_?.jpg' 1 '? 는 글자 하나 (가을hdrtsq_12.jpg 는 안 된다)'
    Expect '앱hdrtsq_*_체크리스트.txt' 1 '시작~끝 모양 (_옛 · 새앱 은 안 된다)'
    Expect 'hdrtsqthumb*' 2 '패턴 단독 (xhdrtsqthumb.png 는 안 된다)'
    if (Search '가을_*.jpg') { $mw = Ms; Mark ($mw -lt 1000) ("와일드카드 속도: '가을_*.jpg' → {0:N0}개 {1}ms (기대: 평소 수준, 1,000ms 미만 · 'n' 은 {2}ms)" -f (Cnt), $mw, $mn) } else { Tool "'가을_*.jpg' 로 검색하지 못함" }

    ""
    "[4] folder: · file: · 필터 속도"
    Expect 'hdrtsqkind' 2 '조건 없이'
    Expect 'hdrtsqkind folder:' 1 'folder: (폴더만)'
    Expect 'hdrtsqkind file:' 1 'file: (파일만)'
    if (Search 'n folder:') { $mf = Ms; Mark ($mf -lt 1000) ("필터 속도: 'n folder:' → {0:N0}개 {1}ms (기대: 1,000ms 미만 · 'n' 은 {2}ms)" -f (Cnt), $mf, $mn) } else { Tool "'n folder:' 로 검색하지 못함" }
    if (Search 'n file:') { $mf = Ms; Mark ($mf -lt 1000) ("필터 속도: 'n file:' → {0:N0}개 {1}ms (기대: 1,000ms 미만 · 'n' 은 {2}ms)" -f (Cnt), $mf, $mn) } else { Tool "'n file:' 로 검색하지 못함" }

    ""
    "[4-2] 메뉴 → 필터링 → 종류 → 폴더만 · 파일만 · 조건 지우기"
    if (Search 'hdrtsqkind') {
        foreach ($c in @(@{ L = '폴더만'; Q = 'hdrtsqkind folder:'; N = 1 }, @{ L = '파일만'; Q = 'hdrtsqkind file:'; N = 1 }, @{ L = '조건 지우기'; Q = 'hdrtsqkind'; N = 2 })) {
            $prev = [Drv]::FooterText()
            $ids0 = [Drv]::Ids()
            $err = ClickPath @('필터링', '종류', $c.L)
            if ($err) { Tool $err; break }
            $got = WaitFooter $prev $ids0
            Mark ($got -and [Drv]::GetSearch() -eq $c.Q -and (Cnt) -eq $c.N) ("종류 → {0}: 검색창 '{1}' / {2}개 (기대: '{3}' / {4}개, 곧바로 검색)" -f $c.L, [Drv]::GetSearch(), (Cnt), $c.Q, $c.N)
        }
    } else { Tool "'hdrtsqkind' 로 검색하지 못함" }

    ""
    "[4-3] 검색어 지우기 X"
    if (Search 'hdrtsqname') {
        $shown = [Drv]::Shown('ClearSearchButton')
        [Drv]::ClickId('ClearSearchButton'); [Drv]::Wait(1000)
        Mark ($shown -and [Drv]::GetSearch() -eq '' -and [Drv]::FooterText() -notmatch '개\s*결과') ("글자가 있을 때 X 보임 {0} → 누르면 검색어 '{1}' / 하단 '{2}' (기대: 예 → 빈 칸 · 결과 없음)" -f $(if ($shown) { '예' } else { '아니오' }), [Drv]::GetSearch(), [Drv]::FooterText())
    } else { Tool "'hdrtsqname' 로 검색하지 못함" }
}

if ($script:tool -eq 0) {
    ""
    "[4-4] 다른 조건과 조합 (file: + 크기 · folder: + 경로)"
    "    시험 항목: hdrtsqcmb_big.png 3,000,000 B · hdrtsqcmb_small.png 1,000 B · 폴더 hdrtsqcmb_dir.png"
    "              cmbsub\ 안에 폴더 hdrtsqcmb_photos · 파일 hdrtsqcmb_photos.txt / cmbother\ 안에 폴더 hdrtsqcmb_photos"
    Expect 'hdrtsqcmb png' 3 '조건 없이 (파일 2 + 폴더 1)'
    Expect 'hdrtsqcmb png file:' 2 'file: (폴더 빠짐)'
    Expect 'hdrtsqcmb png file: >2MB' 1 'file: + 크기 >2MB (big 만)'
    Expect 'hdrtsqcmb png file: <2MB' 1 'file: + 크기 <2MB (small 만)'
    Expect 'hdrtsqcmb_photos folder:' 2 'folder: 만 (두 폴더)'
    Expect ('hdrtsqcmb_photos "' + $cmbIn + '\"') 2 '경로만 (cmbsub 안의 폴더 + 파일)'
    Expect ('hdrtsqcmb_photos folder: "' + $cmbIn + '\"') 1 'folder: + 경로 (cmbsub 안의 폴더만)'
}

if ($script:tool -eq 0) {
    ""
    "[5] 검색 기록 팝업"
    if (-not (OpenHist)) { Mark $false '빈 검색창 클릭 → 검색 기록이 뜨지 않음' }
    else {
        $items = HistItems
        Mark ($items.Count -gt 0) ("빈 검색창 클릭 → 검색 기록 {0}줄 뜸 (기대: 뜬다)" -f $items.Count)
        $bad = @($items | Where-Object { $_.Raw -match 'HdrTracer\.App' -or -not $_.Text })
        Mark ($bad.Count -eq 0) ("기록 줄이 검색어 글자로 보인다 (이상한 줄 {0}개, 예: {1}) (기대: 0)" -f $bad.Count, (($items | Select-Object -First 3 | ForEach-Object { $_.Raw }) -join ' · '))
        $noBtn = @($items | Where-Object { -not (RowOf $_.Text) })
        Mark ($noBtn.Count -eq 0) ("모든 줄에 버튼 두 개(고정 · 삭제) 있음 (없는 줄 {0}개) (기대: 0)" -f $noBtn.Count)
        $r = RowOf 'hdrtsqname'
        if (-not $r) { Tool "기록에서 'hdrtsqname' 줄을 찾지 못함" }
        else {
            $prev = [Drv]::FooterText()
            $ids0 = [Drv]::Ids()
            [Drv]::LeftAt([int]($r[0] + 40), [int](($r[1] + $r[3]) / 2))
            $got = WaitFooter $prev $ids0
            Mark ($got -and [Drv]::GetSearch() -eq 'hdrtsqname' -and (Cnt) -eq 1) ("기록 'hdrtsqname' 클릭 → 검색어 '{0}' / {1}개 (기대: 'hdrtsqname' / 1개)" -f [Drv]::GetSearch(), (Cnt))
        }
    }
    CloseHist

    ""
    "[6] 고정 순서 · Ctrl+숫자 · 삭제"
    $k = (Pins).Count
    if ($k + 3 -gt 9) { Write-Host "  [건너뜀] 이미 고정이 $k 개라 3개를 더하면 Ctrl+1~9 를 넘는다 → 고정을 몇 개 풀고 다시 실행" }
    else {
        foreach ($x in 'hdrtsqpin_a', 'hdrtsqpin_b', 'hdrtsqpin_c') { [void](Search $x) }
        foreach ($x in 'hdrtsqpin_a', 'hdrtsqpin_b', 'hdrtsqpin_c') {
            if (-not (OpenHist)) { Tool '검색 기록이 뜨지 않음'; break }
            $r = RowOf $x
            if (-not $r) { Tool "기록에서 '$x' 줄을 찾지 못함"; break }
            [Drv]::LeftAt([int](($r[4] + $r[6]) / 2), [int](($r[5] + $r[7]) / 2)); [Drv]::Wait(800)
        }
        if ($script:tool -eq 0) {
            $pn = Pins
            $tail = @($pn | Select-Object -Last 3)
            Mark (($tail -join ',') -eq 'hdrtsqpin_a,hdrtsqpin_b,hdrtsqpin_c' -and $pn.Count -eq $k + 3) ("a → b → c 순서로 고정 → 고정 목록 끝 '{0}' (기대: hdrtsqpin_a, hdrtsqpin_b, hdrtsqpin_c 가 맨 뒤에 차례로)" -f ($tail -join ', '))
            $items = HistItems
            $pinned = @($items | Where-Object { $_.Pinned } | ForEach-Object { $_.Text })
            $ia = [array]::IndexOf($pinned, 'hdrtsqpin_a'); $ib = [array]::IndexOf($pinned, 'hdrtsqpin_b'); $ic = [array]::IndexOf($pinned, 'hdrtsqpin_c')
            Mark ($ia -ge 0 -and $ia -lt $ib -and $ib -lt $ic -and $ic -eq $pinned.Count - 1) ("팝업 고정 줄 위에서부터: {0} (기대: 고정한 순서대로, a · b · c 가 고정 줄 맨 끝)" -f ($pinned -join ' · '))
            CloseHist
            $keys = @(@{ N = $k + 1; Vk = 0x31 + $k; Want = 'hdrtsqpin_a'; L = "Ctrl+$($k + 1)" }, @{ N = $k + 3; Vk = 0x61 + $k + 2; Want = 'hdrtsqpin_c'; L = "Ctrl+숫자패드 $($k + 3)" }, @{ N = $k + 2; Vk = 0x62 + $k; Want = 'hdrtsqpin_b'; L = "Ctrl+숫자패드 $($k + 2)" })
            foreach ($c in $keys) {
                [void](Search 'hdrtsqkind')
                [void][Drv]::Fg($script:h)
                $prev = [Drv]::FooterText()
                [Drv]::Ctrl([byte]$c.Vk)
                $got = WaitFooter $prev
                Mark ($got -and [Drv]::GetSearch() -eq $c.Want) ("{0} → 검색어 '{1}' (기대: '{2}', 위에서 {3}번째 고정)" -f $c.L, [Drv]::GetSearch(), $c.Want, $c.N)
            }
            $nPin = (Pins).Count
            if ($nPin -lt 9) {
                [void](Search 'hdrtsqname')
                [void][Drv]::Fg($script:h)
                $f1 = [Drv]::FooterText()
                [Drv]::Ctrl([byte](0x31 + $nPin)); [Drv]::Wait(1500)
                Mark ([Drv]::GetSearch() -eq 'hdrtsqname' -and [Drv]::FooterText() -eq $f1) ("고정 {0}개일 때 Ctrl+{1} → 검색어 '{2}' / 하단 그대로 {3} (기대: 아무 일도 없다)" -f $nPin, ($nPin + 1), [Drv]::GetSearch(), $(if ([Drv]::FooterText() -eq $f1) { '예' } else { '아니오' }))
            }
            if (OpenHist) {
                $r = RowOf 'hdrtsqpin_c'
                if ($r) {
                    [Drv]::LeftAt([int](($r[8] + $r[10]) / 2), [int](($r[9] + $r[11]) / 2)); [Drv]::Wait(900)
                    $still = @(HistItems | Where-Object { $_.Text -eq 'hdrtsqpin_c' }).Count
                    Mark ($still -eq 0 -and (Pins) -notcontains 'hdrtsqpin_c' -and (Hist) -notcontains 'hdrtsqpin_c') ("'hdrtsqpin_c' 줄의 삭제 버튼 → 팝업 {0}줄 · 고정 목록 {1} · 검색 기록 {2} (기대: 0 · 없음 · 없음)" -f $still, $(if ((Pins) -contains 'hdrtsqpin_c') { '있음' } else { '없음' }), $(if ((Hist) -contains 'hdrtsqpin_c') { '있음' } else { '없음' }))
                } else { Tool "기록에서 'hdrtsqpin_c' 줄을 찾지 못함" }
            }
            CloseHist
        }
    }
}

""
"[정리] 시험 폴더 지우기 · 앱 종료 → 검색 기록 · 고정 · 마지막 검색어 되돌림 → 다시 켬"
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
CloseHist
$name = [Drv]::ExitByMenu($script:pidNow, $script:h)
$sw = [Diagnostics.Stopwatch]::StartNew()
while ((Procs).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 60) { Start-Sleep -Milliseconds 100 }
if ((Procs).Count -gt 0) { Tool "앱이 종료되지 않아 settings.json 을 되돌리지 못함 → 처음 기록: $($h0 -join ', ') / 고정: $($pins0 -join ', ')" }
else {
    $raw = [IO.File]::ReadAllText($cfg)
    foreach ($pair in @(@('SearchHistory', $bH, $false), @('PinnedSearches', $bP, $false), @('LastSearchQuery', $bL, $true))) {
        if (-not $pair[1]) { continue }
        $m = if ($pair[2]) { Scalar $raw $pair[0] } else { Block $raw $pair[0] }
        if ($m) { $raw = $raw.Substring(0, $m.Index) + $pair[1].Value + $raw.Substring($m.Index + $m.Length) }
    }
    [IO.File]::WriteAllText($cfg, $raw, (New-Object Text.UTF8Encoding($bom)))
    Start-Process -FilePath $exe
    $w = $null
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $w -and $sw.Elapsed.TotalSeconds -lt 60) { $w = Wins | Select-Object -First 1; if (-not $w) { Start-Sleep -Milliseconds 200 } }
    if ($w) {
        $script:pidNow = $w.Id
        [void](Attach $w.MainWindowHandle)
        while (-not [Drv]::SearchEnabled() -and $sw.Elapsed.TotalSeconds -lt 120) { [Drv]::Wait(200) }
        if ($q0 -and [Drv]::GetSearch() -ne $q0) { [void][Drv]::SetText($q0) }
    } else { Tool '다시 켠 앱 창이 뜨지 않음' }
    $h9 = Hist; $p9 = Pins
    Mark ((($h9 -join '|') -eq ($h0 -join '|')) -and (($p9 -join '|') -eq ($pins0 -join '|'))) ("검색 기록 · 고정이 처음과 같다 (기록 {0}→{1}개 · 고정 {2}→{3}개)" -f $h0.Count, $h9.Count, $pins0.Count, $p9.Count)
}

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 이름 · 확장자 · 와일드카드 · folder: · file: 검색, 속도, 0건 안내, 타이핑 중 미검색, 필터 메뉴 · X, 검색 기록 · 고정 순서 · Ctrl+숫자 · 삭제가 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
