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
function Show([string]$s) { return ($s -replace "`r?`n", '⏎') }
function Ex([string]$full) { $x = "\\?\$full"; return ([IO.File]::Exists($x) -or [IO.Directory]::Exists($x)) }
function P([string]$n) { return (Join-Path $dir $n) }
function RowParts([int]$k) { return @([Drv]::TextAt($k) -split ' \| ') }
function SlotOf([string]$n) {
    for ($k = 0; $k -lt [Drv]::SlotCount; $k++) { $ps = RowParts $k; if ($ps -contains $n -or @($ps | Where-Object { $_.TrimEnd() -eq $n.TrimEnd() }).Count -gt 0) { return $k } }
    return -1
}
function Visible([string]$n) { return ((SlotOf $n) -ge 0) }
function SelectNames([string[]]$names) {
    Unsel
    [void][Drv]::ScrollTop(); [Drv]::Wait(200)
    $ks = @($names | ForEach-Object { SlotOf $_ })
    if (@($ks | Where-Object { $_ -lt 0 }).Count -gt 0) { return -1 }
    Click $ks[0]
    for ($i = 1; $i -lt $ks.Count; $i++) { CtrlClick $ks[$i] }
    if ([Drv]::SelUia() -ne $names.Count) { return -1 }
    return $ks[0]
}
function Go2([string]$q) {
    $script:curQ = $q
    Unsel
    if (-not (Search $q)) { Tool "$q 로 검색하지 못함"; return $false }
    return $true
}
function MsgOf([string]$txt) { $m = @(@($txt -split ' \| ') | Where-Object { $_ -match '보낼까요' }); if ($m.Count) { return $m[0] } else { return '' } }
function SafeOk([string]$txt, [string[]]$names, [string]$allow) {
    if ([Drv]::GetSearch() -ne $script:curQ) { return $false }
    $lines = @((MsgOf $txt) -split "`r?`n")
    if ($allow) { return ($lines[-1].TrimEnd() -eq $allow.TrimEnd() -and (MsgOf $txt) -match '이 파일을 휴지통으로 보낼까요') }
    if ($txt -match '⚠') { return $false }
    $body = @($lines | Select-Object -Skip 2)
    if ($names.Count -eq 1) { return ($body.Count -eq 1 -and $body[0].TrimEnd() -eq (P $names[0]).TrimEnd()) }
    $want = @($names | ForEach-Object { $_.TrimEnd() } | Sort-Object)
    $got = @($body | ForEach-Object { $_.TrimEnd() } | Sort-Object)
    return (($want -join '|') -eq ($got -join '|'))
}
function Flow([string]$via, [string[]]$names, [string]$first, [string]$perm, [int]$permCount = -1, [string]$allow = '') {
    $r = [pscustomobject]@{ Ok = $false; First = ''; Perm = ''; PermAct = ''; PermBad = ''; Shell = @(); Report = ''; Notes = @(); GoneMs = -1; Other = @() }
    $k = SelectNames $names
    if ($k -lt 0) { Tool ("선택하지 못함: {0}" -f ($names -join ', ')); return $null }
    if ($via -eq 'menu') { $e = Menu $k '휴지통으로 삭제'; if ($e) { Tool $e; return $null } }
    else { [void][Drv]::Fg($hwnd); [Drv]::Press(0x2E, $false) }
    $h = [Drv]::WaitConfirm($pid0, $hwnd, 3000)
    if ($h -eq [IntPtr]::Zero) { $r.Ok = $true; return $r }
    $r.First = [Drv]::DlgText($h)
    if ($first -eq 'cancel') {
        if (-not [Drv]::CancelConfirm($h, $pid0, $hwnd)) { Tool '확인 창을 [취소] 로 닫지 못함 → 직접 [취소] 를 눌러 주세요'; return $null }
        Back; $r.Ok = $true; return $r
    }
    if (-not (SafeOk $r.First $names $allow)) { [void][Drv]::CancelConfirm($h, $pid0, $hwnd); Tool ("확인 창 대상이 시험 항목과 다름 → [취소] 함 ('{0}')" -f (Show $r.First)); return $null }
    $foot0 = [Drv]::FooterText()
    $seen = @{}
    $sw = [Diagnostics.Stopwatch]::StartNew()
    if (-not [Drv]::OkConfirm($h)) { [void][Drv]::CancelConfirm($h, $pid0, $hwnd); Tool '[확인] 을 누르지 못함 → [취소] 함'; return $null }
    $seen[[long]$h] = 1
    $noteAt = -1
    while ($sw.ElapsedMilliseconds -lt 25000) {
        $pops = @([Drv]::Popups($pid0, $hwnd))
        $fg = [Drv]::GetForegroundWindow()
        if ($fg -ne $hwnd -and $fg -ne [IntPtr]::Zero -and [Drv]::PidOf($fg) -eq $pid0 -and $pops -notcontains $fg) { $pops += $fg }
        $live = 0
        foreach ($w in $pops) {
            if ($seen.ContainsKey([long]$w)) { continue }
            $cls = [Drv]::ClsOf($w)
            $tx = [Drv]::DlgText($w)
            if ($tx -match '휴지통으로 보낼 수 없는') {
                $seen[[long]$w] = 1; $live++
                $r.Perm = $tx
                $m = [regex]::Match($tx, '없는 항목이 (\d+)개')
                $cnt = $(if ($m.Success) { [int]$m.Groups[1].Value } else { -1 })
                if ($perm -eq 'ok' -and $permCount -ge 0 -and $cnt -ne $permCount) { $r.PermBad = "영구 삭제 대상 $cnt 개 (기대 $permCount) → [취소] 함"; [void][Drv]::CancelConfirm($w, $pid0, $hwnd); $r.PermAct = '취소(대상 수 다름)' }
                elseif ($perm -eq 'ok') { [void][Drv]::OkConfirm($w); $r.PermAct = '확인' }
                else { [void][Drv]::CancelConfirm($w, $pid0, $hwnd); $r.PermAct = '취소' }
            }
            elseif ($tx -match '삭제하지 못한 항목') {
                [Drv]::Wait(200)
                $r.Report = [Drv]::DlgText($w)
                $seen[[long]$w] = 1; $live++
                if (-not [Drv]::OkConfirm($w)) { [Drv]::CloseWin($w) }
            }
            elseif ($cls -notlike 'HwndWrapper*') {
                [Drv]::Wait(300)
                $r.Shell += ("{0} '{1}' [{2}] 버튼({3})" -f $cls, [Drv]::Title($w), (Show ([Drv]::DlgText($w))), [Drv]::Buttons($w))
                $seen[[long]$w] = 1; $live++
                $b = [Drv]::ClickPrefix($w, '취소')
                if (-not $b) { [Drv]::CloseWin($w) }
            }
            elseif ($tx -and $tx -notmatch '보낼까요') { $seen[[long]$w] = 1; $r.Other += (Show $tx) }
        }
        $f = [Drv]::FooterText()
        if ($f -and $f -ne $foot0 -and $f -notmatch '개 결과|개 선택' -and $r.Notes -notcontains $f) { $r.Notes += $f; if ($noteAt -lt 0) { $noteAt = $sw.ElapsedMilliseconds } }
        if ($r.GoneMs -lt 0 -and -not (Visible $names[0])) { $r.GoneMs = $sw.ElapsedMilliseconds }
        $open = @([Drv]::Popups($pid0, $hwnd) | Where-Object { -not $seen.ContainsKey([long]$_) -and [Drv]::DlgText($_) }).Count
        if ($noteAt -ge 0 -and $sw.ElapsedMilliseconds - $noteAt -ge 1200 -and $open -eq 0) { break }
        [Drv]::Wait(60)
    }
    foreach ($w in @([Drv]::Popups($pid0, $hwnd))) { if ($seen.ContainsKey([long]$w) -and [Drv]::DlgText($w)) { [Drv]::CloseWin($w); [Drv]::Wait(300) } }
    Back
    $r.Ok = $true
    return $r
}
function RecycleItems {
    $res = @()
    try {
        $sh = New-Object -ComObject Shell.Application
        foreach ($it in @($sh.NameSpace(10).Items())) {
            $from = $null; try { $from = $it.ExtendedProperty('System.Recycle.DeletedFrom') } catch { }
            if ($from -and ($from.TrimEnd('\') -eq $dir -or $from -like "$dir\*")) { $res += [pscustomobject]@{ Name = $it.Name; Path = $it.Path } }
        }
    } catch { }
    return $res
}
function InBin([string]$n) { return (@(RecycleItems | Where-Object { $_.Name -eq $n -or $_.Name -eq [IO.Path]::GetFileNameWithoutExtension($n) }).Count -gt 0) }
function Lock([string]$full) { return [IO.File]::Open($full, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None) }
function Desc($r) {
    if (-not $r) { return '(실행 못 함)' }
    $s = @()
    $s += "첫 확인 창 '" + (Show (MsgOf $r.First)) + "'"
    if ($r.Shell.Count) { $s += "Windows 창: " + ($r.Shell -join ' / ') }
    if ($r.Perm) { $s += "영구 삭제 창 '" + (Show (@($r.Perm -split ' \| ') | Where-Object { $_ -match '휴지통으로 보낼 수 없는' } | Select-Object -First 1)) + "' → " + $r.PermAct }
    if ($r.PermBad) { $s += $r.PermBad }
    if ($r.Report) { $s += "실패 보고 창 '" + (Show $r.Report) + "'" }
    if ($r.Other.Count) { $s += "그 밖의 창: " + ($r.Other -join ' / ') }
    $s += "하단 '" + ($r.Notes -join "' → '") + "'"
    return ($s -join ' · ')
}

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer pd test'
$prot = 'C:\ProgramData\hdrpd_p.'
$pid0 = $p.Id
$Qa = 'hdrpd_a "' + $dir + '\"'
$Qc = 'hdrpd_c "' + $dir + '\"'
$Qd = 'hdrpd_d "' + $dir + '\"'
$Qf = 'hdrpd_f "' + $dir + '\"'
$Qr = 'hdrpd_r "' + $dir + '\"'
$Qp = 'hdrpd_p "C:\ProgramData\"'
$script:curQ = ''
$L1 = $null; $L2 = $null; $L3 = $null

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다$(if ($Only) { " · 이번에는 [$Only] 가 든 묶음만 확인한다" })"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 4분)"
">>> '$dir' 에 시험 항목(이름 끝 점 · 공백 포함)을 만들고, 이 터미널이 그중 일부를 잠근다 (PID $PID)"
">>> 삭제 [확인] 은 확인 창의 대상이 그 단계의 시험 항목과 정확히 같을 때만 누른다. 영구 삭제 [확인] 은 대상 개수까지 맞을 때만"
">>> 시스템 보호 경로 확인용으로 '$prot' 폴더 하나를 만들고, ⚠ 확인 창의 대상이 정확히 그 폴더일 때만 [확인] 한다 (앱은 이것을 지우지 않아야 한다)"
">>> Windows 자체 오류 창이 뜨면 [취소] 를 누른다. 끝나면 잠금을 풀고 시험 항목 · 휴지통의 시험 항목 · 새 검색 기록을 지우고 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 8) { "결과 목록에 보이는 줄이 $([Drv]::SlotCount)개 → 창을 키운 뒤 다시 실행"; return }
if (@(StrayDlgs).Count -gt 0) { "앱에 대화 상자가 떠 있음 ($(AppPops)) → 내용을 확인해 닫고 다시 실행"; return }
if ((Ex $dir) -or (Ex $prot)) { "'$dir' 또는 '$prot' 가 이미 있음 → 이 스크립트가 만든 것이 아니면 확인 후 지우고 다시 실행"; return }
$q0 = [Drv]::GetSearch()
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$allQ = @($Qa, $Qc, $Qd, $Qf, $Qr, $Qp)
$h0 = @($h0 | Where-Object { $allQ -notcontains $_ })
if ($h0.Count + $allQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 시험 검색어 $($allQ.Count)개를 넣으면 10개를 넘는다 → 기록을 $($h0.Count + $allQ.Count - 10)개 지우고 다시 실행"; return }
"처음: 검색어 '$q0' / 검색 기록 $($h0.Count)개 / 정렬 $(GetSort)"

[IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_a_dl") | Out-Null
[IO.File]::WriteAllText("$dir\hdrpd_a_dl\hdrpd_inner.txt", 'x')
[IO.File]::WriteAllText("$dir\hdrpd_a_fl.txt", 'x')
[IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_a_dot.") | Out-Null
1..3 | ForEach-Object { [IO.File]::WriteAllText("$dir\hdrpd_c$_.txt", 'x') }
1..2 | ForEach-Object { [IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_cp$_.") | Out-Null }
1..2 | ForEach-Object { [IO.File]::WriteAllText("$dir\hdrpd_d_m$_.txt", 'x') }
1..2 | ForEach-Object { [IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_d_pp$_.") | Out-Null }
[IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_f_mx0.") | Out-Null
1..3 | ForEach-Object { [IO.File]::WriteAllText("$dir\hdrpd_f_mx$_.txt", 'x') }
[IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_f_hf0.") | Out-Null
[IO.File]::WriteAllText("$dir\hdrpd_f_hf_lock.txt", 'x')
[IO.File]::WriteAllText("$dir\hdrpd_r_n1.txt", 'x')
[IO.File]::WriteAllText("$dir\hdrpd_r_n2.txt", 'x')
[IO.Directory]::CreateDirectory("\\?\$dir\hdrpd_r_dotdir.") | Out-Null
[IO.File]::WriteAllText("\\?\$dir\hdrpd_r_dotfile.txt.", 'x')
[IO.File]::WriteAllText("\\?\$dir\hdrpd_r_sp.txt ", 'x')
[IO.Directory]::CreateDirectory("\\?\$prot") | Out-Null
$L1 = Lock "$dir\hdrpd_a_dl\hdrpd_inner.txt"
$L2 = Lock "$dir\hdrpd_a_fl.txt"
$L3 = Lock "$dir\hdrpd_f_hf_lock.txt"
"준비: 시험 항목 $(@([IO.Directory]::GetFileSystemEntries("\\?\$dir")).Count)개 · 잠금 3개 (이 터미널 PID $PID)"
[Drv]::Wait(3000)

if ((Go) -and (@(1..11 + 13, 15, 16, 18, 23, 24) | Where-Object { Want $_ }).Count -gt 0) {
    ""
    "─── 잠긴 파일 · 영구 삭제 창 ('$Qa') ───"
    if (Go2 $Qa) {
        if ((Cnt) -ne 3) { Tool "$Qa 결과가 $(Cnt) 개 (기대: 3)" }
    }
    if (Go) {
        ""
        "[2][3][4][5][23][24] 잠긴 파일 hdrpd_a_fl.txt 삭제"
        $r = Flow 'key' @('hdrpd_a_fl.txt') 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $vis = Visible 'hdrpd_a_fl.txt'; $ex = Ex (P 'hdrpd_a_fl.txt')
            if (Want 2) { Mark ($r.Report -match '\[다른 프로그램이 사용 중\] 1' -and $r.Report -match 'hdrpd_a_fl\.txt') "실패 보고 창 '삭제하지 못한 항목' 에 [다른 프로그램이 사용 중] 1 · hdrpd_a_fl.txt (기대: 그렇게 분류)" }
            if (Want 3) { $m = [regex]::Match($r.Report, '▸ ([^⏎\r\n|]*\(PID ' + $PID + '\))'); Mark $m.Success ("잠근 프로그램 '{0}' (기대: 이 터미널 · PID {1})" -f $(if ($m.Success) { $m.Groups[1].Value.Trim() } else { '없음' }), $PID) }
            if (Want 4) { Mark ($r.Shell.Count -eq 0 -and $r.Report) ("Windows 자체 창 {0}개 · 우리 실패 보고 창 {1} (기대: 0 · 뜸)" -f $r.Shell.Count, [bool]$r.Report) }
            if (Want 5) { Mark ($r.Report -match '위에 표시된 프로그램을 닫고 다시 시도하세요') "안내 '위에 표시된 프로그램을 닫고 다시 시도하세요.' 있음 (기대: 있음)" }
            if (Want 23) { Mark (-not $r.Perm) ("잠긴 파일에 영구 삭제 제안 {0} (기대: 없음)" -f $(if ($r.Perm) { '있음' } else { '없음' })) }
            if (Want 24) { Mark ($vis -and $ex -and $r.Notes -contains '0개 성공, 1개 실패') ("지우지 못한 hdrpd_a_fl.txt: 목록에 남음 {0} · 파일 남음 {1} · 하단 '{2}' (기대: True · True · '0개 성공, 1개 실패')" -f $vis, $ex, ($r.Notes -join ' / ')) }
        }
    }
    if ((Go) -and (Want 1)) {
        ""
        "[1] 폴더 안쪽 파일이 잠긴 폴더 hdrpd_a_dl 삭제 (알려진 제약: Windows 오류 창이 먼저 뜬다 → [취소] → 영구 삭제 창 → [취소])"
        $r = Flow 'menu' @('hdrpd_a_dl') 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $keep = (Ex (P 'hdrpd_a_dl')) -and (Ex (P 'hdrpd_a_dl\hdrpd_inner.txt'))
            Mark ($keep -and (Visible 'hdrpd_a_dl') -and @(StrayDlgs).Count -eq 0) ("폴더와 안쪽 잠긴 파일 그대로 {0} · 목록에 남음 {1} · Windows 창 {2}개 · 영구 삭제 창 {3} (기대: True · True · 체크리스트대로면 1 · 취소)" -f $keep, (Visible 'hdrpd_a_dl'), $r.Shell.Count, $(if ($r.Perm) { $r.PermAct } else { '안 뜸' }))
        }
    }
    if ((Go) -and ((Want 6) -or (Want 16))) {
        ""
        "[6][16] 잠금 해제 ($L2.Close()) → 다시 삭제하면 휴지통으로"
        $L2.Close(); $L2.Dispose(); $L2 = $null
        [Drv]::Wait(500)
        $r = Flow 'key' @('hdrpd_a_fl.txt') 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $ok = -not $r.Report -and -not $r.Perm -and -not (Ex (P 'hdrpd_a_fl.txt')) -and (InBin 'hdrpd_a_fl.txt') -and -not (Visible 'hdrpd_a_fl.txt')
            if (Want 6) { Mark $ok ("실패 창 {0} · 파일 남음 {1} · 휴지통에 있음 {2} · 목록에서 사라짐 {3} ms (기대: 없음 · False · True · 사라짐)" -f [bool]$r.Report, (Ex (P 'hdrpd_a_fl.txt')), (InBin 'hdrpd_a_fl.txt'), $r.GoneMs) }
            if (Want 16) { Mark ($r.Notes[0] -eq '휴지통으로 삭제: hdrpd_a_fl.txt') ("1개 휴지통 → 하단 '{0}' (기대: '휴지통으로 삭제: hdrpd_a_fl.txt')" -f $r.Notes[0]) }
        }
    }
    if ((Go) -and (Want 7)) {
        ""
        "[7] 이름 끝이 점인 폴더 hdrpd_a_dot. 가 검색된다"
        Mark (Visible 'hdrpd_a_dot.') ("'{0}' 결과에 'hdrpd_a_dot.' 줄 있음 {1} · 실제 폴더 {2} (기대: True · True)" -f $Qa, (Visible 'hdrpd_a_dot.'), (Ex (P 'hdrpd_a_dot.')))
    }
    if ((Go) -and (@(8, 9, 10, 11) | Where-Object { Want $_ }).Count -gt 0) {
        ""
        "[8][9][10][11] hdrpd_a_dot. 삭제 → 첫 확인 [확인] → 영구 삭제 창 [취소]"
        $r = Flow 'menu' @('hdrpd_a_dot.') 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            if (Want 8) { Mark ($r.Perm -and $r.First) "첫 확인 창 다음에 '영구 삭제' 확인 창이 한 번 더 뜸 (기대: 뜬다)" }
            if (Want 9) { Mark ($r.Perm -match '되돌릴 수 없습니다' -and $r.Perm -match '휴지통으로 보낼 수 없는 항목이 1개') "영구 삭제 창에 '휴지통으로 보낼 수 없는 항목이 1개' · '되돌릴 수 없습니다' 있음 (기대: 있음)" }
            if (Want 10) { Mark ((Ex (P 'hdrpd_a_dot.')) -and (Visible 'hdrpd_a_dot.') -and -not $r.Report) ("[취소] 뒤 폴더 남음 {0} · 목록에 남음 {1} · 실패 보고 창 {2} (기대: True · True · 안 뜸)" -f (Ex (P 'hdrpd_a_dot.')), (Visible 'hdrpd_a_dot.'), $(if ($r.Report) { '뜸' } else { '안 뜸' })) }
            if (Want 11) { Mark ($r.Notes[0] -eq '삭제를 취소했습니다.') ("하단 '{0}' (기대: '삭제를 취소했습니다.')" -f $r.Notes[0]) }
        }
    }
    if ((Go) -and (@(13, 15, 18) | Where-Object { Want $_ }).Count -gt 0) {
        ""
        "[13][15][18] hdrpd_a_dot. 삭제 → 첫 확인 [확인] → 영구 삭제 창 [확인]"
        $r = Flow 'key' @('hdrpd_a_dot.') 'ok' 'ok' 1
        if ($r) {
            "    " + (Desc $r)
            if (Want 13) { Mark ($r.PermAct -eq '확인' -and -not (Ex (P 'hdrpd_a_dot.')) -and $r.GoneMs -ge 0 -and -not (Visible 'hdrpd_a_dot.')) ("폴더 사라짐 {0} · 목록에서 사라짐 {1} ms (기대: True · 사라짐)" -f (-not (Ex (P 'hdrpd_a_dot.'))), $r.GoneMs) }
            if ((Want 15) -or (Want 18)) { Mark ($r.Notes[0] -eq '영구 삭제: hdrpd_a_dot.') ("1개 영구 삭제 → 하단 '{0}' (기대: '영구 삭제: hdrpd_a_dot.')" -f $r.Notes[0]) }
        }
    }
}

if ((Go) -and (Want 12)) {
    ""
    "─── [12] 일부만 취소 ('$Qc': 파일 3 + 끝 점 폴더 2 → 영구 삭제 창 [취소]) ───"
    if ((Go2 $Qc) -and (Cnt) -ne 5) { Tool "$Qc 결과가 $(Cnt) 개 (기대: 5)" }
    if (Go) {
        $names = @('hdrpd_c1.txt', 'hdrpd_c2.txt', 'hdrpd_c3.txt', 'hdrpd_cp1.', 'hdrpd_cp2.')
        $r = Flow 'menu' $names 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $cGone = @(1..3 | Where-Object { -not (Ex (P "hdrpd_c$_.txt")) -and (InBin "hdrpd_c$_.txt") }).Count
            $cpKeep = @(1..2 | Where-Object { (Ex (P "hdrpd_cp$_.")) -and (Visible "hdrpd_cp$_.") }).Count
            Mark ($r.Notes[0] -eq '3개 항목을 휴지통으로 보냈습니다.  ·  취소 2개' -and -not $r.Report -and $cGone -eq 3 -and $cpKeep -eq 2) ("하단 '{0}' · 실패 창 {1} · 휴지통으로 간 파일 {2}/3 · 남은 끝 점 폴더(목록에도) {3}/2 (기대: '3개 항목을 휴지통으로 보냈습니다.  ·  취소 2개' · 안 뜸 · 3 · 2)" -f $r.Notes[0], $(if ($r.Report) { '뜸' } else { '안 뜸' }), $cGone, $cpKeep)
        }
    }
}

if ((Go) -and ((Want 17) -or (Want 19))) {
    ""
    "─── [17][19] 여러 개 전부 휴지통 / 여러 개 전부 영구 ('$Qd') ───"
    if ((Go2 $Qd) -and (Cnt) -ne 4) { Tool "$Qd 결과가 $(Cnt) 개 (기대: 4)" }
    if ((Go) -and (Want 17)) {
        $r = Flow 'key' @('hdrpd_d_m1.txt', 'hdrpd_d_m2.txt') 'ok' 'cancel'
        if ($r) { "    " + (Desc $r); Mark ($r.Notes[0] -eq '2개 항목을 휴지통으로 보냈습니다.' -and -not $r.Perm -and (InBin 'hdrpd_d_m1.txt') -and (InBin 'hdrpd_d_m2.txt')) ("하단 '{0}' · 휴지통에 둘 다 있음 {1} (기대: '2개 항목을 휴지통으로 보냈습니다.' · True)" -f $r.Notes[0], ((InBin 'hdrpd_d_m1.txt') -and (InBin 'hdrpd_d_m2.txt'))) }
    }
    if ((Go) -and (Want 19)) {
        $r = Flow 'menu' @('hdrpd_d_pp1.', 'hdrpd_d_pp2.') 'ok' 'ok' 2
        if ($r) { "    " + (Desc $r); Mark ($r.Notes[0] -eq '2개 항목을 영구 삭제했습니다.' -and -not (Ex (P 'hdrpd_d_pp1.')) -and -not (Ex (P 'hdrpd_d_pp2.'))) ("하단 '{0}' · 두 폴더 사라짐 {1} (기대: '2개 항목을 영구 삭제했습니다.' · True)" -f $r.Notes[0], (-not (Ex (P 'hdrpd_d_pp1.')) -and -not (Ex (P 'hdrpd_d_pp2.')))) }
    }
}

if ((Go) -and (@(14, 20, 21, 23, 24) | Where-Object { Want $_ }).Count -gt 0) {
    ""
    "─── [20] 휴지통+영구 섞임 / [14][21][23][24] 일부 실패 + 영구 ('$Qf') ───"
    if ((Go2 $Qf) -and (Cnt) -ne 6) { Tool "$Qf 결과가 $(Cnt) 개 (기대: 6)" }
    if ((Go) -and (Want 20)) {
        $r = Flow 'key' @('hdrpd_f_mx0.', 'hdrpd_f_mx1.txt', 'hdrpd_f_mx2.txt', 'hdrpd_f_mx3.txt') 'ok' 'ok' 1
        if ($r) { "    " + (Desc $r); Mark ($r.Notes[0] -eq '4개 삭제 (영구 삭제 1개)' -and -not (Ex (P 'hdrpd_f_mx0.'))) ("하단 '{0}' (기대: '4개 삭제 (영구 삭제 1개)')" -f $r.Notes[0]) }
    }
    if ((Go) -and (@(14, 21, 23, 24) | Where-Object { Want $_ }).Count -gt 0) {
        $r = Flow 'menu' @('hdrpd_f_hf0.', 'hdrpd_f_hf_lock.txt') 'ok' 'ok' 1
        if ($r) {
            "    " + (Desc $r)
            if (Want 21) { Mark ($r.Notes[0] -eq '1개 성공, 1개 실패  ·  영구 삭제 1개') ("하단 '{0}' (기대: '1개 성공, 1개 실패  ·  영구 삭제 1개')" -f $r.Notes[0]) }
            if (Want 14) { Mark ($r.Report -match 'hdrpd_f_hf_lock\.txt' -and $r.Report -notmatch 'hdrpd_f_hf0' -and $r.Report -match "\(PID $PID\)") "실패 보고 창에 잠긴 hdrpd_f_hf_lock.txt 만 (이 터미널 PID 와 함께) · 성공한 hdrpd_f_hf0. 은 없음 (기대: 그렇다)" }
            if (Want 23) { Mark ($r.PermAct -eq '확인' -and $r.Perm -match '없는 항목이 1개') ("잠긴 파일 + 끝 점 폴더 → 영구 삭제 창 대상 수 '{0}' (기대: 1개, 잠긴 파일은 제안 안 함)" -f [regex]::Match($r.Perm, '없는 항목이 \d+개').Value) }
            if (Want 24) { Mark ((Visible 'hdrpd_f_hf_lock.txt') -and (Ex (P 'hdrpd_f_hf_lock.txt')) -and -not (Visible 'hdrpd_f_hf0.')) ("실패한 hdrpd_f_hf_lock.txt 목록에 남음 {0} · 성공한 hdrpd_f_hf0. 목록에서 사라짐 {1} (기대: True · True)" -f (Visible 'hdrpd_f_hf_lock.txt'), (-not (Visible 'hdrpd_f_hf0.'))) }
        }
    }
}

if ((Go) -and ((Want 22) -or (Want 24))) {
    ""
    "─── [22] 시스템 보호 경로는 영구 삭제로 승격되지 않는다 ('$prot') ───"
    if ((Go2 $Qp) -and (SlotOf 'hdrpd_p.') -lt 0) { Tool "$Qp 결과에 hdrpd_p. 가 없음" }
    if (Go) {
        $r = Flow 'key' @('hdrpd_p.') 'ok' 'cancel' -1 $prot
        if ($r) {
            "    " + (Desc $r)
            $ok = (MsgOf $r.First) -match '^⚠️' -or $r.First -match '⚠️ 주의'
            if (Want 22) { Mark ($ok -and -not $r.Perm -and $r.Report -match '\[시스템 보호 경로\] 1' -and $r.Report -match '안전을 위해 영구 삭제로 올리지 않았습니다' -and (Ex $prot)) ("첫 확인 창 ⚠️ {0} · 영구 삭제 창 {1} · 실패 보고 [시스템 보호 경로] + '안전을 위해…' {2} · 폴더 남음 {3} (기대: 있음 · 안 뜸 · 있음 · True)" -f $ok, $(if ($r.Perm) { '뜸' } else { '안 뜸' }), ($r.Report -match '\[시스템 보호 경로\]' -and $r.Report -match '안전을 위해'), (Ex $prot)) }
            if (Want 24) { Mark (Visible 'hdrpd_p.') ("지우지 못한 보호 경로 폴더가 목록에 남음 {0} (기대: True)" -f (Visible 'hdrpd_p.')) }
        }
    }
}

if ((Go) -and (Want 25)) {
    ""
    "─── [25] 확인창 없이 영구 삭제되는 경우가 없다 ('$Qr': 보통 파일 2 + 끝 점 폴더 · 끝 점 파일 · 끝 공백 파일) ───"
    $special = @('hdrpd_r_dotdir.', 'hdrpd_r_dotfile.txt.', 'hdrpd_r_sp.txt ')
    $normal = @('hdrpd_r_n1.txt', 'hdrpd_r_n2.txt')
    if ((Go2 $Qr) -and (Cnt) -ne 5) { Tool "$Qr 결과가 $(Cnt) 개 (기대: 5)" }
    $all = @($normal + $special)
    if (Go) {
        $r = Flow 'key' $all 'cancel' 'cancel'
        if ($r) {
            $left = @($all | Where-Object { Ex (P $_) }).Count
            Mark ($r.First -and $left -eq 5) ("A: 5개 Del → 첫 확인 창 {0} → [취소] → 남은 항목 {1}/5 (기대: 뜸 · 5)" -f [bool]$r.First, $left)
        }
    }
    if (Go) {
        $r = Flow 'menu' $all 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $sl = @($special | Where-Object { Ex (P $_) }).Count
            $nb = @($normal | Where-Object { -not (Ex (P $_)) -and (InBin $_) }).Count
            Mark ($r.Perm -match '없는 항목이 3개' -and $sl -eq 3 -and $nb -eq 2) ("B: 5개 우클릭 삭제 → [확인] → 영구 삭제 창 {0} → [취소] → 영구 대상 남음 {1}/3 · 보통 파일 휴지통에 {2}/2 (기대: '…항목이 3개' · 3 · 2)" -f $(if ($r.Perm) { [regex]::Match($r.Perm, '없는 항목이 \d+개').Value } else { '안 뜸' }), $sl, $nb)
        }
    }
    if (Go) {
        $r = Flow 'key' @('hdrpd_r_dotfile.txt.') 'ok' 'cancel'
        if ($r) {
            "    " + (Desc $r)
            $sl = @($special | Where-Object { Ex (P $_) }).Count
            Mark ($r.Perm -match '없는 항목이 1개' -and $sl -eq 3) ("C: 끝 점 파일 1개 Del → [확인] → 영구 삭제 창 {0} → [취소] → 영구 대상 남음 {1}/3 (기대: '…항목이 1개' · 3)" -f $(if ($r.Perm) { [regex]::Match($r.Perm, '없는 항목이 \d+개').Value } else { '안 뜸' }), $sl)
        }
    }
}

""
"[정리] 대화 상자 · 잠금 · 시험 항목 · 휴지통의 시험 항목 · 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
[void][Drv]::Fg($hwnd)
CloseDlgs
foreach ($s in @(StrayDlgs)) { "  앱에 남은 대화 상자를 닫음: $([Drv]::Info($s))"; [Drv]::CloseWin($s) }
[void](CloseHist)
Unsel
foreach ($l in @($L1, $L2, $L3)) { if ($l) { try { $l.Close(); $l.Dispose() } catch { } } }
[Drv]::Wait(500)
try { [IO.Directory]::Delete("\\?\$dir", $true) } catch { "  시험 폴더를 지우지 못함: $($_.Exception.Message)" }
try { if (Ex $prot) { [IO.Directory]::Delete("\\?\$prot", $true) } } catch { "  '$prot' 를 지우지 못함: $($_.Exception.Message)" }
$rbn = 0
foreach ($it in @(RecycleItems)) {
    $rp = $it.Path
    if ($rp -and (Split-Path $rp -Leaf) -like '$R*') {
        $ip = Join-Path (Split-Path $rp -Parent) ('$I' + (Split-Path $rp -Leaf).Substring(2))
        Remove-Item -LiteralPath $rp -Recurse -Force -ErrorAction SilentlyContinue
        Remove-Item -LiteralPath $ip -Force -ErrorAction SilentlyContinue
        $rbn++
    }
}
$rbLeft = @(RecycleItems).Count
$extra = @(Hist | Where-Object { $allQ -contains $_ })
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
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and -not (Ex $dir) -and -not (Ex $prot) -and $rbLeft -eq 0) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} / 시험 폴더 남음 {3} · 보호 경로 시험 폴더 남음 {4} / 휴지통의 시험 항목 지움 {5}개 · 남음 {6} / 검색어 '{7}'" -f $h0.Count, $h9.Count, (GetSort), (Ex $dir), (Ex $prot), $rbn, $rbLeft, [Drv]::GetSearch()) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { if ($Only) { "판정: 정상 - [$Only] 항목이 기대대로 동작한다" } else { "판정: 정상 - 6-2 삭제 실패 진단 · 영구 삭제 25개 항목이 모두 기대대로 동작한다" } }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
