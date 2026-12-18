param([string]$Only)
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
}
'@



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
function Show([string]$s) { return ($s -replace "`r?`n", '⏎') }
function DdNames { return @([regex]::Matches([Drv]::SelTexts(), 'hdrdd_\d+\.txt') | ForEach-Object { $_.Value } | Sort-Object -Unique) }
function SlotName([int]$k) { $m = [regex]::Match([Drv]::TextAt($k), 'hdrdd_\d+\.txt'); if ($m.Success) { return $m.Value } else { return '' } }
function Files([string]$d) { if (-not (Test-Path -LiteralPath $d)) { return @() }; return @(Get-ChildItem -LiteralPath $d -File -Force -ErrorAction SilentlyContinue) }
function ClearDir([string]$d) { Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
function SameAsSrc([string]$d, [string[]]$names) {
    $got = @(Files $d)
    $gn = @($got | ForEach-Object { $_.Name } | Sort-Object)
    $bad = @($got | Where-Object { $s = Join-Path $src $_.Name; -not (Test-Path -LiteralPath $s) -or (Get-Item -LiteralPath $s).Length -ne $_.Length }).Count
    $srcLeft = @($names | Where-Object { Test-Path -LiteralPath (Join-Path $src $_) }).Count
    return [pscustomobject]@{ Ok = ((($gn -join '|') -eq (($names | Sort-Object) -join '|')) -and $bad -eq 0 -and $srcLeft -eq $names.Count); Got = $gn.Count; Names = ($gn -join ', '); Bad = $bad; SrcLeft = $srcLeft }
}
function OpenExp([string]$folder) {
    $before = @([Drv]::Explorers())
    Start-Process -FilePath explorer.exe -ArgumentList ('"' + $folder + '"')
    $sw = [Diagnostics.Stopwatch]::StartNew(); $h = [IntPtr]::Zero
    while ($sw.ElapsedMilliseconds -lt 10000 -and $h -eq [IntPtr]::Zero) { [Drv]::Wait(200); $n = @([Drv]::Explorers() | Where-Object { $before -notcontains $_ }); if ($n.Count) { $h = $n[0] } }
    if ($h -eq [IntPtr]::Zero) { return [IntPtr]::Zero }
    [Drv]::Wait(800)
    [Drv]::MoveWin($h, $script:ex[0], $script:ex[1], $script:ex[2], $script:ex[3])
    [Drv]::Wait(1200)
    $script:opened += $h
    return $h
}
function CloseExp([IntPtr]$h) {
    if ($h -eq [IntPtr]::Zero) { return }
    [Drv]::CloseWin($h)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000 -and @([Drv]::Explorers()) -contains $h) { [Drv]::Wait(150) }
}
function Drag([int]$k, [IntPtr]$exp, [bool]$cursorTest = $false, [int]$dx = 0, [int]$dy = 0) {
    $r = [pscustomobject]@{ Ok = $false; StartMs = -1; Hung = $false; Notice = ''; N = 0; A = 0; B = 0; Pt = '' }
    $pt = [Drv]::EmptyPoint($exp)
    if (-not $pt) { Tool "탐색기 창에서 놓을 빈 곳을 찾지 못함"; return $null }
    $r.Pt = "$($pt[0]),$($pt[1])"
    [void][Drv]::Fg($hwnd)
    $x = [int]([Drv]::ListLeft + [Drv]::ListWidth * 0.35); $y = [int]([Drv]::ListTop + [Drv]::RowH * ($k + 0.5))
    if ($dx -or $dy) { $x = $dx; $y = $dy }
    $arrow = [Drv]::CursorStd(32512); $wait = [Drv]::CursorStd(32514); $ibeam = [Drv]::CursorStd(32513); $hand = [Drv]::CursorStd(32649)
    $f0 = [Drv]::FooterText()
    [Drv]::Down($x, $y); [Drv]::Wait(120)
    for ($i = 1; $i -le 6; $i++) { [Drv]::MoveTo($x + $i * 4, $y); [Drv]::Wait(25) }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 25000) {
        $c = [Drv]::CursorNow()
        if ([Drv]::Hung($hwnd)) { $r.Hung = $true }
        if ($c -ne $arrow -and $c -ne $wait -and $c -ne $ibeam -and $c -ne $hand -and $c -ne 0) { break }
        [Drv]::MoveTo($x + 24 + ($sw.ElapsedMilliseconds / 50 % 2), $y); [Drv]::Wait(40)
    }
    $r.StartMs = $sw.ElapsedMilliseconds
    if ($r.StartMs -ge 25000) { [Drv]::Up(); Tool "끌기가 시작되지 않음 (25초)"; return $null }
    $sx = $x + 24; $sy = $y
    for ($i = 1; $i -le 30; $i++) { [Drv]::MoveTo([int]($sx + ($pt[0] - $sx) * $i / 30), [int]($sy + ($pt[1] - $sy) * $i / 30)); [Drv]::Wait(20) }
    for ($i = 0; $i -lt 8; $i++) { [Drv]::MoveTo($pt[0] + ($i % 2), $pt[1]); [Drv]::Wait(80) }
    $f = [Drv]::FooterText(); if ($f -ne $f0) { $r.Notice = $f }
    if ($cursorTest) {
        $r.N = [Drv]::CursorNow()
        [Drv]::KeyD(0x11); for ($i = 0; $i -lt 5; $i++) { [Drv]::MoveTo($pt[0] + ($i % 2), $pt[1] + 1); [Drv]::Wait(80) }; $r.A = [Drv]::CursorNow(); [Drv]::KeyU(0x11)
        for ($i = 0; $i -lt 4; $i++) { [Drv]::MoveTo($pt[0] + ($i % 2), $pt[1]); [Drv]::Wait(80) }
        $n2 = [Drv]::CursorNow()
        [Drv]::KeyD(0x10); for ($i = 0; $i -lt 5; $i++) { [Drv]::MoveTo($pt[0] + ($i % 2), $pt[1] + 1); [Drv]::Wait(80) }; $r.B = [Drv]::CursorNow(); [Drv]::KeyU(0x10)
        for ($i = 0; $i -lt 4; $i++) { [Drv]::MoveTo($pt[0] + ($i % 2), $pt[1]); [Drv]::Wait(80) }
        if ($n2 -ne $r.N) { $r.N = -1 }
        [Drv]::KeyD(0x1B); [Drv]::Wait(60); [Drv]::KeyU(0x1B); [Drv]::Wait(300)
        [Drv]::Up()
    }
    else { [Drv]::Up() }
    [Drv]::Wait(300)
    $f = [Drv]::FooterText(); if (-not $r.Notice -and $f -ne $f0) { $r.Notice = $f }
    $r.Ok = $true
    return $r
}
function WaitCopy([string]$d, [int]$limit = 240) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $last = -1; $stable = [Diagnostics.Stopwatch]::StartNew(); $log = @(); $fgs = @(); $done = @{}
    while ($sw.Elapsed.TotalSeconds -lt $limit) {
        $fi = [Drv]::FgInfo(); if ($fgs -notcontains $fi) { $fgs += $fi }
        $ops = @([Drv]::OpWindows())
        $open = 0
        foreach ($w in $ops) {
            $nm = [Drv]::AllNames($w)
            if ($nm -notmatch '건너뛰기') { continue }
            $open++
            $ca = [Drv]::CheckAll($w)
            $b = [Drv]::Skip($w)
            $key = "$([Drv]::Title($w)) / " + $(if ($nm -match '암호화하지 않고') { '암호화하지 않고 복사할지' } elseif ($nm -match '이름이 같은|바꾸기') { '이름 겹침' } else { ($nm.Substring(0, [math]::Min(60, $nm.Length))) })
            if ($b) { $log += "[$key] → '$b'$(if ($ca) { ' + 모든 항목에 같은 작업' })"; [Drv]::Wait(800) }
        }
        $n = @(Files $d).Count
        if ($n -ne $last -or $ops.Count -gt 0) { $last = $n; $stable.Restart() }
        if ($stable.ElapsedMilliseconds -ge 3000 -and ($n -gt 0 -or $sw.Elapsed.TotalSeconds -gt 8)) { break }
        [Drv]::Wait(300)
    }
    return [pscustomobject]@{ Count = $last; Sec = [math]::Round($sw.Elapsed.TotalSeconds, 1); Log = $log; Left = @([Drv]::OpWindows()).Count; Fgs = $fgs }
}
function Pick([int[]]$ks, [int]$shiftTo = -1) {
    Unsel
    [void][Drv]::ScrollTop(); [Drv]::Wait(200)
    Click $ks[0]
    if ($shiftTo -ge 0) { ShiftClick $shiftTo }
    for ($i = 1; $i -lt $ks.Count; $i++) { CtrlClick $ks[$i] }
    return @(DdNames)
}
function UserSids { return @('S-1-5-32-545', 'S-1-5-11', 'S-1-1-0', [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) }
function CanUserRead([string]$path) {
    try {
        $acl = Get-Acl -LiteralPath $path -ErrorAction Stop
        foreach ($a in $acl.Access) {
            if ($a.AccessControlType -ne 'Allow') { continue }
            try { $sid = $a.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value } catch { continue }
            if ($script:sids -contains $sid -and ($a.FileSystemRights -band [Security.AccessControl.FileSystemRights]::ReadData)) { return $true }
        }
        return $false
    } catch { return $false }
}
function BigCheck([string]$label, [string]$q, [bool]$onlyC) {
    ClearDir $dstD
    if (-not (Search $q)) { Tool "$q 로 검색하지 못함"; return }
    $n = Cnt
    $e = ExportTo $csv
    if ($e) { [void][Drv]::CloseDialogs($pid0); Tool "CSV 저장 실패: $e"; return }
    [void](Search $q)
    Unsel
    Click 0
    [Drv]::Ctrl(0x41)
    $sel = WaitSel -1 6000
    if ($sel -le 0 -and @([Drv]::Lit()).Count -lt 3) { Tool "Ctrl+A 가 되지 않음"; return }
    $r = Drag 2 $expD
    if (-not $r) { return }
    $w = WaitCopy $dstD 300
    [void][Drv]::Fg($hwnd)
    $srcRows = @(Import-Csv -LiteralPath $csv -Header Name, Path, Size, Date -Encoding UTF8 | Select-Object -Skip 1)
    $srcRows = @($srcRows | Where-Object { $pp = if ($_.Path.Length -ge 248) { "\\?\" + $_.Path } else { $_.Path }; -not [IO.Directory]::Exists($pp) })
    $notC = @($srcRows | Where-Object { -not $_.Path.StartsWith('C:\', [StringComparison]::OrdinalIgnoreCase) }).Count
    $cmp = [StringComparer]::OrdinalIgnoreCase
    $byName = New-Object 'System.Collections.Generic.Dictionary[string,System.Collections.Generic.List[object]]' ($cmp)
    foreach ($row in $srcRows) { if (-not $byName.ContainsKey($row.Name)) { $byName[$row.Name] = New-Object System.Collections.Generic.List[object] }; $byName[$row.Name].Add($row) }
    $copied = @(Files $dstD)
    $cset = New-Object 'System.Collections.Generic.HashSet[string]' ($cmp)
    foreach ($c in $copied) { [void]$cset.Add($c.Name) }
    $notIn = @($copied | Where-Object { -not $byName.ContainsKey($_.Name) })
    $sizeBad = @($copied | Where-Object { $nm = $_.Name; $len = $_.Length; $byName.ContainsKey($nm) -and @($byName[$nm] | Where-Object { $_.Size -ne '' -and [long]$_.Size -eq $len }).Count -eq 0 })
    $missing = @($byName.Keys | Where-Object { -not $cset.Contains($_) })
    $explained = 0; $unexp = @()
    $enc = 0
    foreach ($nm in $missing) {
        $rd = @($byName[$nm] | Where-Object { CanUserRead $_.Path })
        $ok = @($rd | Where-Object { $pp = if ($_.Path.Length -ge 248) { "\\?\" + $_.Path } else { $_.Path }; try { -not ([IO.File]::GetAttributes($pp) -band [IO.FileAttributes]::Encrypted) } catch { $true } })
        if ($rd.Count -eq 0) { $explained++ } elseif ($ok.Count -eq 0) { $explained++; $enc++ } elseif ($unexp.Count -lt 10) { $unexp += "$nm ($($rd[0].Path))" }
    }
    $um = [regex]::Match($r.Notice, '읽을 수 없는 항목 ([\d,]+)개는')
    $nEx = $(if ($um.Success) { [int]($um.Groups[1].Value -replace ',', '') } else { 0 })
    Write-Host ("    {0}: 결과 {1:N0}줄 (파일 {2:N0} · 서로 다른 이름 {3:N0}) · 끌기 시작까지 {4} ms · 응답 없음 {5} · 하단 '{6}'" -f $label, $n, $srcRows.Count, $byName.Count, $r.StartMs, $r.Hung, $r.Notice)
    Write-Host ("    복사 {0:N0}개 ({1}초{2}) · 결과에 없는 파일 {3} · 크기 다름 {4} · 복사 안 된 이름 {5} (일반 사용자가 못 읽어 보임 {6} · 그중 암호화(EFS) 파일이라 건너뜀 {10}) · 설명 안 되는 빠짐 {7} · 앱이 뺀 수 {8}{9}" -f $copied.Count, $w.Sec, $(if ($w.Log.Count) { ", 탐색기 창에서 누름 " + ($w.Log -join ' / ') } else { '' }), $notIn.Count, $sizeBad.Count, $missing.Count, $explained, ($missing.Count - $explained), $nEx, $(if ($onlyC) { " · C: 밖의 줄 $notC" } else { '' }), $enc)
    Write-Host ("    복사 중 맨 앞 창: " + ($w.Fgs -join ' / ') + $(if ($w.Left) { " · 끝날 때 남은 작업 창 $($w.Left)개" } else { '' }))
    if ($unexp.Count) { Write-Host ("    설명 안 되는 빠짐: " + ($unexp -join ' / ')) }
    if ($notIn.Count) { Write-Host ("    결과에 없는 파일: " + (($notIn | Select-Object -First 10 | ForEach-Object { $_.Name }) -join ' / ')) }
    if ($sizeBad.Count) { Write-Host ("    크기 다름: " + (($sizeBad | Select-Object -First 10 | ForEach-Object { "$($_.Name) $($_.Length) B" }) -join ' / ')) }
    return [pscustomobject]@{ NotIn = $notIn.Count; SizeBad = $sizeBad.Count; Unexp = ($missing.Count - $explained); NotC = $notC; Ok = ($copied.Count -gt 0 -and $notIn.Count -eq 0 -and $sizeBad.Count -eq 0 -and ($missing.Count - $explained) -eq 0 -and (-not $onlyC -or $notC -eq 0)); Copied = $copied.Count; R = $r; NEx = $nEx; Notice = $r.Notice }
}

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$menuName = '결과 내보내기 (CSV)'
$base = 'D:\HdrTracer dd test'
$src = Join-Path $base 'src'
$dstD = Join-Path $base 'dstD'
$dstC = Join-Path $env:TEMP 'hdrdd_dstC'
$desk = [Environment]::GetFolderPath('Desktop')
$csv = Join-Path $env:TEMP 'hdr_dd_src.csv'
$pid0 = $p.Id
$NF = 60
$Q1 = 'hdrdd_ "' + $src + '\"'
$Q2 = '*.txt'
$Q3 = '*.txt C:\'
$script:opened = @()
$script:sids = UserSids
$res = @{}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다$(if ($Only) { " · 이번에는 [$Only] 가 든 묶음만 확인한다" })"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 5분). 스크립트가 마우스로 앱의 줄을 끌어 탐색기 창에 놓는다"
">>> 탐색기 창은 스크립트가 앱 옆 빈 자리에 열고 끝나면 닫는다. 끌어 놓는 곳: '$dstD' · '$dstC' · 바탕 화면('$desk', 시험 파일 하나)"
">>> 커서 확인은 놓지 않고 Esc 로 취소한다. *.txt 끌기에서 탐색기가 '건너뛰기' 를 물으면 스크립트가 '건너뛰기' 를 누른다"
">>> 끝나면 시험 폴더 · 복사된 파일 · 바탕 화면 시험 파일 · CSV · 새 검색 기록을 지우고 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 14) { "결과 목록에 보이는 줄이 $([Drv]::SlotCount)개 → 창을 키워 14줄 넘게 보이게 한 뒤 다시 실행"; return }
if (@(StrayDlgs).Count -gt 0) { "앱에 대화 상자가 떠 있음 ($(AppPops)) → 닫고 다시 실행"; return }
if ((Test-Path -LiteralPath $base) -or (Test-Path -LiteralPath $dstC) -or @(Get-ChildItem -LiteralPath $desk -Filter 'hdrdd_*' -Force -ErrorAction SilentlyContinue).Count) { "'$base' · '$dstC' · 바탕 화면의 hdrdd_* 중 이미 있는 것이 있음 → 확인 후 지우고 다시 실행"; return }
$ar = [Drv]::WinRect($hwnd)
$wa = [System.Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
$lw = $ar[0] - $wa.Left - 30; $rw = $wa.Right - ($ar[0] + $ar[2]) - 30
$script:appRect0 = $null
if ($lw -lt 600 -and $rw -lt 600) {
    $nw = [math]::Min($ar[2], $wa.Width - 650)
    if ($nw -ge 600) {
        $script:appRect0 = $ar
        [Drv]::MoveWin($hwnd, ($wa.Left + 10), $ar[1], $nw, $ar[3]); [Drv]::Wait(600)
        [Drv]::Init($hwnd); [Drv]::SetMain($hwnd)
        "    탐색기 창 자리를 만들려고 앱 창을 왼쪽으로 옮김 ({0},{1} {2}x{3} → {4},{1} {5}x{3} · 끝나면 되돌림)" -f $ar[0], $ar[1], $ar[2], $ar[3], ($wa.Left + 10), $nw
        $ar = [Drv]::WinRect($hwnd)
        $lw = $ar[0] - $wa.Left - 30; $rw = $wa.Right - ($ar[0] + $ar[2]) - 30
    }
}
if ($lw -ge 600) { $script:ex = @(($wa.Left + 10), $ar[1], [math]::Min($lw, 900), [math]::Min(560, $wa.Bottom - $ar[1] - 10)) }
elseif ($rw -ge 600) { $script:ex = @(($ar[0] + $ar[2] + 20), $ar[1], [math]::Min($rw, 900), [math]::Min(560, $wa.Bottom - $ar[1] - 10)) }
else { "앱 창 옆에 탐색기 창을 둘 자리(폭 600 이상)가 없음 (앱 창 {0},{1} {2}x{3} · 화면 {4}x{5}) → 앱 창을 한쪽으로 옮기거나 줄인 뒤 다시 실행" -f $ar[0], $ar[1], $ar[2], $ar[3], $wa.Width, $wa.Height; return }
$q0 = [Drv]::GetSearch()
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$newQ = @(@($Q1, $Q2, $Q3) | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록이 10개를 넘게 된다 → 기록을 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 검색 기록 $($h0.Count)개 / 정렬 $(GetSort) / 탐색기 창 자리 $($script:ex -join ',')"

[IO.Directory]::CreateDirectory($src) | Out-Null
[IO.Directory]::CreateDirectory($dstD) | Out-Null
[IO.Directory]::CreateDirectory($dstC) | Out-Null
for ($i = 1; $i -le $NF; $i++) { [IO.File]::WriteAllText((Join-Path $src ('hdrdd_{0:D2}.txt' -f $i)), ('x' * ($i * 10))) }
[Drv]::Wait(3000)

$expD = [IntPtr]::Zero
if ((Go) -and (@(1, 4, 5, 6, 7, 12, 13, 14, 8, 9, 10, 11) | Where-Object { Want $_ }).Count -gt 0) {
    $expD = OpenExp $dstD
    if ($expD -eq [IntPtr]::Zero) { Tool "'$dstD' 탐색기 창을 열지 못함" }
}

if ((Go) -and (@(1, 4, 5, 6, 7, 12, 13, 14) | Where-Object { Want $_ }).Count -gt 0) {
    ""
    "─── 같은 D: 드라이브 폴더로 ('$Q1' → '$dstD') ───"
    if (-not (Search $Q1)) { Tool "$Q1 로 검색하지 못함" } elseif ((Cnt) -ne $NF) { Tool "$Q1 결과가 $(Cnt) 개 (기대: $NF)" }
    if ((Go) -and (Want 4)) {
        $nm = @(Pick @(0)); ClearDir $dstD
        $r = Drag 0 $expD $true
        if ($r) {
            [Drv]::Wait(800)
            $cnt = @(Files $dstD).Count
            Mark ($r.N -ne -1 -and $r.N -ne 0 -and $r.N -eq $r.A -and $r.N -ne $r.B -and $cnt -eq 0) ("[4] {0} 을 탐색기 위로 끌고 있는 동안 커서: 그냥 {1} · Ctrl(복사) {2} · Shift(이동) {3} → 그냥 = 복사 {4} · 이동과 다름 {5} · Esc 로 취소 뒤 복사된 파일 {6} (기대: True · True · 0)" -f $nm[0], $r.N, $r.A, $r.B, ($r.N -eq $r.A), ($r.N -ne $r.B), $cnt)
        }
    }
    if ((Go) -and ((Want 1) -or (Want 6))) {
        $nm = @(Pick @(0)); ClearDir $dstD
        $r = Drag 0 $expD
        if ($r) { $w = WaitCopy $dstD 30; $s = SameAsSrc $dstD $nm; $res['d1'] = $s.Ok; Mark $s.Ok ("[1] {0} → D: 폴더: 복사됨 {1}개 ({2}) · 크기 다름 {3} · 원본 남음 {4}/1 (기대: 1 · 0 · 1)" -f $nm[0], $s.Got, $s.Names, $s.Bad, $s.SrcLeft) }
    }
    if ((Go) -and ((Want 5) -or (Want 6))) {
        $nm = @(Pick @(2, 6) 4); ClearDir $dstD
        if ($nm.Count -ne 4) { Tool "2~5번째 줄 + 7번째 줄 선택이 되지 않음 ($($nm -join ', '))" }
        else {
            $r = Drag 3 $expD
            if ($r) { $w = WaitCopy $dstD 30; $s = SameAsSrc $dstD $nm; $res['d5'] = $s.Ok; Mark $s.Ok ("[5] 3번째 클릭 · 5번째 Shift+클릭 · 7번째 Ctrl+클릭 (키는 뗀 채) → 4번째 줄을 눌러 끌기 → 복사 {0}개 ({1}) · 원본 남음 {2}/4 (기대: 선택한 4개 전부)" -f $s.Got, $s.Names, $s.SrcLeft) }
        }
    }
    if ((Go) -and ((Want 13) -or (Want 6))) {
        $nm = @(Pick @(8, 10, 12)); ClearDir $dstD
        if ($nm.Count -ne 3) { Tool "Ctrl 로 3개 선택이 되지 않음" }
        else {
            $r = Drag 10 $expD
            if ($r) { $w = WaitCopy $dstD 30; $s = SameAsSrc $dstD $nm; $res['d13'] = $s.Ok; Mark $s.Ok ("[13] 9 · 11 · 13번째 Ctrl+클릭 → 그중 11번째를 눌러 끌기 → 복사 {0}개 ({1}) (기대: 고른 3개 전부)" -f $s.Got, $s.Names) }
        }
    }
    if ((Go) -and ((Want 12) -or (Want 6))) {
        Unsel; Click 0; [Drv]::Ctrl(0x41)
        $c = WaitSel $NF 3000
        ClearDir $dstD
        if ($c -ne $NF) { Tool "Ctrl+A 뒤 선택 $c 개 (기대 $NF)" }
        else {
            $r = Drag 1 $expD
            if ($r) { $w = WaitCopy $dstD 60; $all = @(Get-ChildItem -LiteralPath $src -File | ForEach-Object { $_.Name }); $s = SameAsSrc $dstD $all; $res['d12'] = $s.Ok; Mark $s.Ok ("[12] 결과 {0}개 Ctrl+A → 2번째 줄을 눌러 끌기 → 복사 {1}개 · 크기 다름 {2} · 원본 남음 {3}/{0} (기대: {0}개 전부)" -f $NF, $s.Got, $s.Bad, $s.SrcLeft) }
        }
    }
    if ((Go) -and (Want 14)) {
        Unsel; Click 0; [Drv]::Ctrl(0x41)
        $c = WaitSel $NF 3000
        Click 3
        $u = [Drv]::SelUia(); $l = Lits; $nm = @(DdNames)
        Mark ($c -eq $NF -and $u -eq 1 -and $l -eq '3') ("[14] 결과 {0}개 Ctrl+A ({1}개 선택) → 4번째 줄 클릭만 → 선택 {2}개 · 강조 {3} (기대: 1개 · 4번째 줄)" -f $NF, $c, $u, (RowsTxt $l))
    }
    if ((Go) -and ((Want 7) -or (Want 6))) {
        $nm = @(Pick @(0)); ClearDir $dstD
        [void][Drv]::Fg($hwnd)
        $p0 = [Drv]::ScrollPct()
        $tx = [int]([Drv]::ListLeft + [Drv]::ListWidth - 6 * [Drv]::Scale); $ty = [int]([Drv]::ListTop + [Drv]::ListHeight * 0.12)
        [Drv]::Down($tx, $ty); [Drv]::Wait(100)
        $dragCur = $false
        $arrow = [Drv]::CursorStd(32512)
        for ($i = 1; $i -le 12; $i++) { [Drv]::MoveTo($tx, $ty + $i * 6); [Drv]::Wait(40); $c = [Drv]::CursorNow(); if ($c -ne $arrow -and $c -ne [Drv]::CursorStd(32649)) { $dragCur = $true } }
        [Drv]::Up(); [Drv]::Wait(600)
        $p1 = [Drv]::ScrollPct()
        $afterBar = @(Files $dstD).Count
        if ($p1 -le $p0) { Tool ("스크롤바 자리({0},{1})를 끌었는데 목록이 움직이지 않음 (스크롤 {2:N1}% → {3:N1}%)" -f $tx, $ty, $p0, $p1) }
        else {
            $nm2 = SlotName 2
            Click 2
            $r = Drag 2 $expD
            if ($r) { $w = WaitCopy $dstD 30; $s = SameAsSrc $dstD @($nm2); $res['d7'] = $s.Ok; Mark ($s.Ok -and $afterBar -eq 0 -and -not $dragCur) ("[7] {0} 클릭 → 스크롤바를 끌어 내림 (스크롤 {1:N1}% → {2:N1}% · 그동안 끌기 커서 {3} · 복사 {4}개) → {5} 끌기 → 복사 {6}개 ({7}) (기대: 끌기 커서 없음 · 0 · 1개)" -f $nm[0], $p0, $p1, $dragCur, $afterBar, $nm2, $s.Got, $s.Names) }
        }
    }
}

if ((Go) -and ((Want 3) -or (Want 6))) {
    ""
    "─── 다른 드라이브로 ('$dstC') ───"
    $expC = OpenExp $dstC
    if ($expC -eq [IntPtr]::Zero) { Tool "'$dstC' 탐색기 창을 열지 못함" }
    else {
        if ([Drv]::GetSearch() -ne $Q1) { [void](Search $Q1) }
        $nm = @(Pick @(0))
        $r = Drag 0 $expC
        if ($r) { $w = WaitCopy $dstC 30; $s = SameAsSrc $dstC $nm; $res['d3'] = $s.Ok; Mark $s.Ok ("[3] {0} (D:) → C: 폴더: 복사 {1}개 · 크기 다름 {2} · 원본 남음 {3}/1 (기대: 1 · 0 · 1)" -f $nm[0], $s.Got, $s.Bad, $s.SrcLeft) }
        CloseExp $expC
    }
}

if ((Go) -and ((Want 2) -or (Want 6))) {
    ""
    "─── 바탕 화면으로 ('$desk') ───"
    $expK = OpenExp $desk
    if ($expK -eq [IntPtr]::Zero) { Tool "바탕 화면 탐색기 창을 열지 못함" }
    else {
        if ([Drv]::GetSearch() -ne $Q1) { [void](Search $Q1) }
        $nm = @(Pick @(5))
        $r = Drag 5 $expK
        if ($r) {
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 15000 -and -not (Test-Path -LiteralPath (Join-Path $desk $nm[0]))) { [Drv]::Wait(200) }
            $got = Test-Path -LiteralPath (Join-Path $desk $nm[0])
            $same = $got -and (Get-Item -LiteralPath (Join-Path $desk $nm[0])).Length -eq (Get-Item -LiteralPath (Join-Path $src $nm[0])).Length
            $other = @(Get-ChildItem -LiteralPath $desk -Filter 'hdrdd_*' -Force | Where-Object { $_.Name -ne $nm[0] }).Count
            $res['d2'] = $same
            Mark ($same -and (Test-Path -LiteralPath (Join-Path $src $nm[0])) -and $other -eq 0) ("[2] {0} → 바탕 화면: 복사됨 {1} · 크기 같음 {2} · 원본 남음 {3} · 다른 시험 파일 {4} (기대: True · True · True · 0)" -f $nm[0], $got, $same, (Test-Path -LiteralPath (Join-Path $src $nm[0])), $other)
        }
        CloseExp $expK
    }
}

if ((Go) -and (Want 6)) {
    ""
    $runs = @($res.Keys | Sort-Object)
    $okRuns = @($runs | Where-Object { $res[$_] })
    Mark ($runs.Count -gt 0 -and $okRuns.Count -eq $runs.Count) ("[6] 놓은 {0}번 모두 실제로 복사가 일어남 {1}/{0} (기대: 전부)" -f $runs.Count, $okRuns.Count)
}

$big = $null
if ((Go) -and (@(8, 9, 11, 14) | Where-Object { Want $_ }).Count -gt 0) {
    ""
    "─── [8][9][11] *.txt (C:+D:) 전체 선택한 채 끌기 → '$dstD' ───"
    $big = BigCheck '*.txt' $Q2 $false
    if ($big) {
        if (Want 8) { Mark $big.Ok ("[8] 복사 {0:N0}개 · 결과에 없는 파일 {1} · 크기 다름 {2} · 설명 안 되는 빠짐 {3} (기대: 수백 개 · 0 · 0 · 0)" -f $big.Copied, $big.NotIn, $big.SizeBad, $big.Unexp) }
        if (Want 9) { Mark ($big.Notice -match '^일반 사용자 권한으로 읽을 수 없는 항목 [\d,]+개는 탐색기가 복사할 수 없어 끌어 놓기에서 뺐습니다\.$') ("[9] 하단 '{0}' (기대: '일반 사용자 권한으로 읽을 수 없는 항목 N개는 … 뺐습니다.')" -f $big.Notice) }
        if (Want 11) { Mark (-not $big.R.Hung -and $big.R.StartMs -le 3000) ("[11] 결과 전체를 끌기 시작할 때 끌기 커서가 나오기까지 {0} ms · 그동안 '응답 없음' {1} (기대: 3초 이하 · False)" -f $big.R.StartMs, $big.R.Hung) }
        if (Want 14) {
            [void][Drv]::Fg($hwnd)
            if ([Drv]::GetSearch() -ne $Q2) { [void](Search $Q2) }
            Unsel; Click 0; [Drv]::Ctrl(0x41)
            $c = WaitSel -1 6000
            Click 4
            $u = [Drv]::SelUia(); $l = Lits
            Mark ($c -gt 2000 -and $u -eq 1 -and $l -eq '4') ("[14] *.txt {0:N0}개 Ctrl+A (전체 선택 모드) → 5번째 줄 클릭만 → 선택 {1}개 · 강조 {2} (기대: 1개 · 5번째 줄)" -f $c, $u, (RowsTxt $l))
        }
    }
}

if ((Go) -and (Want 10)) {
    ""
    "─── [10] *.txt C:\ 만 끌기 → '$dstD' ───"
    $bc = BigCheck '*.txt C:\' $Q3 $true
    if ($bc) { Mark $bc.Ok ("[10] C: 만: 복사 {0:N0}개 · 결과에 없는 파일 {1} · 크기 다름 {2} · 설명 안 되는 빠짐 {3} · C: 밖의 줄 {4} (기대: 0개보다 많음 · 0 · 0 · 0 · 0)" -f $bc.Copied, $bc.NotIn, $bc.SizeBad, $bc.Unexp, $bc.NotC) }
}

""
"[정리] 탐색기 창 · 선택 · 시험 폴더 · 복사된 파일 · 바탕 화면 시험 파일 · CSV · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
foreach ($h in @($script:opened)) { CloseExp $h }
if ($script:appRect0) { $a0 = $script:appRect0; [Drv]::MoveWin($hwnd, $a0[0], $a0[1], $a0[2], $a0[3]); [Drv]::Wait(400); $a1 = [Drv]::WinRect($hwnd); "  앱 창 위치 되돌림: {0},{1} {2}x{3} (처음과 같음 {4})" -f $a1[0], $a1[1], $a1[2], $a1[3], (($a1 -join ',') -eq ($a0 -join ',')) }
foreach ($w in @([Drv]::OpWindows())) { "  남은 탐색기 작업 창: $([Drv]::AllNames($w))" }
[void][Drv]::Fg($hwnd)
CloseDlgs
[void](CloseHist)
Unsel
Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $dstC -Recurse -Force -ErrorAction SilentlyContinue
Get-ChildItem -LiteralPath $desk -Filter 'hdrdd_*' -Force -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $csv -Force -ErrorAction SilentlyContinue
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
$leftDesk = @(Get-ChildItem -LiteralPath $desk -Filter 'hdrdd_*' -Force -ErrorAction SilentlyContinue).Count
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and -not (Test-Path -LiteralPath $base) -and -not (Test-Path -LiteralPath $dstC) -and $leftDesk -eq 0) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} / 시험 폴더 남음 {3} · C: 시험 폴더 남음 {4} · 바탕 화면 시험 파일 {5} / CSV 남음 {6} / 검색어 '{7}'" -f $h0.Count, $h9.Count, (GetSort), (Test-Path -LiteralPath $base), (Test-Path -LiteralPath $dstC), $leftDesk, (Test-Path -LiteralPath $csv), [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { if ($Only) { "판정: 정상 - [$Only] 항목이 기대대로 동작한다" } else { "판정: 정상 - 6-3 앱에서 탐색기로 끌어 놓기 14개 항목이 모두 기대대로 동작한다" } }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
