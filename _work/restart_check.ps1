param([int]$AutoRuns = 10, [int]$UacRuns = 10, [int]$KillRuns = 5, [switch]$SkipUac)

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
if (-not (Test-Path -LiteralPath $exe)) { "HdrTracer.exe를 찾지 못함"; return }
$ver = (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$cacheDir = Join-Path $env:LOCALAPPDATA 'HdrTracer\indexes'
$loadDir = 'D:\hdrload_test'
$loadQ = 'hdrload'
$t0 = Get-Date
$script:h = $hwnd
$script:pidNow = $p.Id

function Cfg { try { return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json) } catch { return $null } }
function Hist { $j = Cfg; if ($j) { return @($j.SearchHistory) } else { return @() } }
function Procs { return @(Get-Process HdrTracer -ErrorAction SilentlyContinue) }
function Wins { return @(Procs | Where-Object { $_.MainWindowHandle -ne 0 -and [Drv]::Vis($_.MainWindowHandle) }) }
function Count { $t = [Drv]::FooterText(); if ($t -match '^([\d,]+)\+?\s') { return [int]($Matches[1] -replace ',', '') } else { return -1 } }

function Attach([IntPtr]$hw) {
    $script:h = $hw
    [Drv]::SetMain($hw)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    do { [Drv]::Init($hw); if ([Drv]::SearchEl -and [Drv]::Footer) { return $true }; [Drv]::Wait(150) } while ($sw.ElapsedMilliseconds -lt 10000)
    return $false
}

function Launch([bool]$uac) {
    if ($uac) { Start-Process explorer.exe -ArgumentList ('"' + $exe + '"') }
    else { Start-Process -FilePath $exe }
}

function WaitStart($old, [int]$sec) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $seen = @{}
    while ($sw.Elapsed.TotalSeconds -lt $sec) {
        foreach ($x in @(Procs | Where-Object { $old -notcontains $_.Id })) {
            $seen[$x.Id] = 1
            if ($x.MainWindowHandle -ne 0 -and [Drv]::Vis($x.MainWindowHandle)) {
                return @{ Ok = $true; Proc = $x; Ms = $sw.ElapsedMilliseconds; Seen = $seen.Count }
            }
        }
        Start-Sleep -Milliseconds 100
    }
    $alive = @(Procs | Where-Object { $old -notcontains $_.Id }).Count
    return @{ Ok = $false; Seen = $seen.Count; Alive = $alive }
}

function SearchNow([string]$q, [int]$sec) {
    [void][Drv]::Fg($script:h)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not [Drv]::SearchEnabled() -and $sw.Elapsed.TotalSeconds -lt 120) { [Drv]::Wait(50) }
    $ready = $sw.ElapsedMilliseconds
    if (-not [Drv]::SearchEnabled()) { return @{ Ok = $false; Text = '검색창이 120초 동안 켜지지 않음' } }
    [void][Drv]::SetSearch($q)
    $sw2 = [Diagnostics.Stopwatch]::StartNew()
    while ($sw2.Elapsed.TotalSeconds -lt $sec) {
        $t = [Drv]::FooterText()
        if ($t -match '\d\s*ms\)') { return @{ Ok = $true; Text = $t; Ready = $ready } }
        [Drv]::Wait(50)
    }
    return @{ Ok = $false; Text = [Drv]::FooterText(); Ready = $ready }
}

function Recover {
    if ((Wins).Count -ge 1) { $w = (Wins)[0]; [void](Attach $w.MainWindowHandle); $script:pidNow = $w.Id; return $true }
    $old = @(Procs | ForEach-Object { $_.Id })
    Launch $false
    $r = WaitStart $old 30
    if (-not $r.Ok) { return $false }
    $script:pidNow = $r.Proc.Id
    [void](Attach $r.Proc.MainWindowHandle)
    [void](SearchNow $q0 20)
    return $true
}

function Round([string]$label, [int]$i, [bool]$kill, [bool]$uac) {
    $old = @(Procs | ForEach-Object { $_.Id })
    if ($kill) {
        Stop-Process -Id $old -Force -ErrorAction SilentlyContinue
    } else {
        $name = [Drv]::ExitByMenu($script:pidNow, $script:h)
        if ($null -eq $name) { Tool "$label ${i}회: 메뉴에서 종료를 누르지 못함"; return $false }
    }
    Launch $uac
    $r = WaitStart $old $(if ($uac) { 90 } else { 30 })
    if (-not $r.Ok) {
        Mark $false ("{0} {1}회: 창이 뜨지 않음 (새 프로세스 {2}개 생김, 지금 살아 있는 것 {3}개)" -f $label, $i, $r.Seen, $r.Alive)
        if (-not (Recover)) { Tool '앱을 다시 띄우지 못함'; return $false }
        return $true
    }
    $script:pidNow = $r.Proc.Id
    if (-not (Attach $r.Proc.MainWindowHandle)) { Tool "$label ${i}회: 새 창에서 검색창을 찾지 못함"; return $false }
    $s = SearchNow $q0 20
    Start-Sleep -Milliseconds 1500
    $alive = -not $r.Proc.HasExited -and [Drv]::Answers($script:h, 5000)
    $n = (Procs).Count
    $w = (Wins).Count
    $ok = $s.Ok -and $alive -and $n -eq 1 -and $w -eq 1
    Mark $ok ("{0} {1,2}회: 창 뜸 {2:N1}초 · 검색 가능까지 {3:N1}초 · 곧바로 검색 '{4}' · 살아 있음 {5} · 프로세스 {6}개 · 창 {7}개" -f $label, $i, ($r.Ms / 1000), ($s.Ready / 1000), $s.Text, $(if ($alive) { '예' } else { '아니오' }), $n, $w)
    return $true
}

function Stage([string]$title, [string]$label, [int]$runs, [bool]$kill, [bool]$uac) {
    $title
    $bad0 = $script:fail
    for ($i = 1; $i -le $runs; $i++) {
        if (-not (Round $label $i $kill $uac)) { return }
    }
    Mark ($script:fail -eq $bad0) ("{0}: {1}번 모두 한 번에 뜸" -f $label, $runs)
}

">>> 앱 버전 $ver  ($exe)"
">>> 이 터미널은 관리자로 열려 있어야 한다"
">>> 앱을 여러 번 끄고 켠다. UAC 단계 말고는 마우스 · 키보드를 건드리지 않는다"
">>> D:\에 시험 폴더 '$loadDir' (파일 5,000개)를 만들었다가 지운다"
">>> 캐시 꼬리표를 바꿔 인덱싱을 한 번 일으킨다 (끝나면 캐시는 다시 저장된다)"
Read-Host "준비됐으면 Enter"
[void](Attach $hwnd)
if (-not [Drv]::SearchEl) { "검색창을 찾지 못함"; return }
$q0 = [Drv]::GetSearch(); if (-not $q0) { $q0 = 'n' }
$j0 = Cfg
$tray = $j0 -and $j0.MinimizeToTrayOnClose
$h0 = Hist
"검색어 '$q0' / 검색 기록 $($h0.Count)개 / 닫으면 트레이로: $(if ($tray) { '켬' } else { '끔' })"
if ((Procs).Count -ne 1) { Tool "시작 전 HdrTracer 프로세스가 $((Procs).Count)개" ; return }

""
Stage "[1] 종료 → 곧바로 다시 실행 (UAC 없이, 가장 빠른 재실행) + 시작 직후 곧바로 검색" '종료 후 즉시 실행' $AutoRuns $false $false

if (-not $SkipUac -and $script:tool -eq 0) {
    ""
    "[2] 종료 → 곧바로 다시 실행, UAC를 키보드로 승인"
    "    UAC 창이 뜨면 키보드로만 승인한다 (← 로 '예'에 간 뒤 Enter). 창이 뜨면 손을 뗀다"
    Read-Host "    준비됐으면 Enter"
    Stage "" '키보드 승인' $UacRuns $false $true
}
if (-not $SkipUac -and $script:tool -eq 0) {
    ""
    "[3] 종료 → 곧바로 다시 실행, UAC를 마우스로 승인"
    "    UAC 창이 뜨면 마우스로 '예'를 누르고 바로 손을 뗀다 (스크립트가 메뉴를 누른다)"
    Read-Host "    준비됐으면 Enter"
    Stage "" '마우스 승인' $UacRuns $false $true
}
if ($script:tool -eq 0) {
    ""
    Stage "[4] 강제 종료 (작업 관리자의 작업 끝내기와 같은 방식) → 곧바로 다시 실행" '강제 종료 후 실행' $KillRuns $true $false
}

if ($script:tool -eq 0) {
    ""
    "[5] 파일 5,000개 만들기 · 이름 바꾸기 · 지우기 동안 계속 검색"
    $h1 = Hist
    if ($h1.Count -ge 10 -and $h1 -notcontains $loadQ) {
        Write-Host "  [건너뜀] 검색 기록이 10개라 '$loadQ' 를 넣으면 가장 오래된 기록이 밀려 사라진다 → 기록 하나를 지우고 다시 실행"
    } else {
        Remove-Item -LiteralPath $loadDir -Recurse -Force -ErrorAction SilentlyContinue
        [void][Drv]::Fg($script:h)
        [void][Drv]::SetSearch($loadQ); [Drv]::Wait(800)
        [Drv]::ResetPing(); [Drv]::StartPing($script:h)
        $steps = @(
            @{ Name = '만들기'; Want = 5001; Code = { param($d) [IO.Directory]::CreateDirectory($d) | Out-Null; 1..50 | ForEach-Object { $s = [IO.Directory]::CreateDirectory("$d\sub$_").FullName; 1..100 | ForEach-Object { [IO.File]::WriteAllText("$s\hdrload$_.txt", 'x') } } } },
            @{ Name = '이름 바꾸기'; Want = 5001; Code = { param($d) Get-ChildItem -LiteralPath $d -Recurse -File | ForEach-Object { [IO.File]::Move($_.FullName, ($_.FullName -replace 'hdrload(\d+)\.txt$', 'hdrload$1_mv.txt')) } } },
            @{ Name = '지우기'; Want = 0; Code = { param($d) Remove-Item -LiteralPath $d -Recurse -Force } }
        )
        foreach ($st in $steps) {
            $job = Start-Job -ScriptBlock $st.Code -ArgumentList $loadDir
            $sw = [Diagnostics.Stopwatch]::StartNew()
            $enters = 0
            while ($job.State -eq 'Running') { [void][Drv]::Fg($script:h); [void][Drv]::SetSearch($loadQ); $enters++; [Drv]::Wait(500) }
            $jobMs = $sw.ElapsedMilliseconds
            Receive-Job $job -ErrorAction SilentlyContinue | Out-Null; Remove-Job $job -Force
            $sw2 = [Diagnostics.Stopwatch]::StartNew()
            while ((Count) -ne $st.Want -and $sw2.Elapsed.TotalSeconds -lt 30) { [void][Drv]::Fg($script:h); [void][Drv]::SetSearch($loadQ); [Drv]::Wait(1000) }
            $c = Count
            $alive = -not (Get-Process -Id $script:pidNow -ErrorAction SilentlyContinue).HasExited -and [Drv]::Answers($script:h, 5000)
            Mark ($c -eq $st.Want -and $alive) ("{0}: {1:N1}초 동안 검색 {2}번 · 결과 {3}개 (기대 {4:N0}개, {5:N1}초 뒤) · 살아 있음 {6}" -f $st.Name, ($jobMs / 1000), $enters, $c, $st.Want, ($sw2.ElapsedMilliseconds / 1000), $(if ($alive) { '예' } else { '아니오' }))
            if ($st.Name -eq '이름 바꾸기') {
                $sw3 = [Diagnostics.Stopwatch]::StartNew()
                do {
                    [Drv]::Wait(500)
                    $nm = @([Drv]::NamesLike('hdrload') | Where-Object { $_ -match '^hdrload\d' })
                    $mv = @($nm | Where-Object { $_ -match '_mv\.txt$' })
                    if ($nm.Count -gt 0 -and $mv.Count -eq $nm.Count) { break }
                    [void][Drv]::Fg($script:h); [void][Drv]::SetSearch($loadQ)
                } while ($sw3.Elapsed.TotalSeconds -lt 30)
                Mark ($nm.Count -gt 0 -and $mv.Count -eq $nm.Count) ("목록에 보이는 파일 이름 {0}개 중 새 이름(hdrload숫자_mv.txt) {1}개 (예: {2})" -f $nm.Count, $mv.Count, (($nm | Select-Object -First 2) -join ', '))
            }
        }
        [Drv]::StopPing()
        Mark ([Drv]::PingHung -eq 0 -and [Drv]::PingMax -lt 5000) ("시험 내내 앱 응답: 가장 긴 응답 {0:N0}ms · 응답 없음 {1}번" -f [Drv]::PingMax, [Drv]::PingHung)
        Remove-Item -LiteralPath $loadDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($script:tool -eq 0) {
    ""
    "[6] 켜져 있을 때 다시 실행 → 새 창 없이 기존 창이 앞으로"
    $pid1 = $script:pidNow
    $oh = [Drv]::OpenOther(); [void][Drv]::Fg($oh); [Drv]::Wait(500)
    $fgBefore = [Drv]::FgTitle()
    $otherFront = [Drv]::GetForegroundWindow() -eq $oh
    Launch $false; Start-Sleep -Seconds 4
    $front = [Drv]::GetForegroundWindow() -eq $script:h
    if (-not $otherFront) { Tool "다시 실행 전에 다른 창을 맨 앞에 두지 못함 (맨 앞 '$fgBefore')" }
    else { Mark ($front -and (Procs).Count -eq 1 -and (Wins).Count -eq 1 -and (Procs)[0].Id -eq $pid1) ("앞 창 '{0}' → 다시 실행 → 맨 앞 '{1}' · 프로세스 {2}개 · 창 {3}개 · 같은 프로세스 {4}" -f $fgBefore, [Drv]::FgTitle(), (Procs).Count, (Wins).Count, $(if ((Procs)[0].Id -eq $pid1) { '예' } else { '아니오' })) }
    [Drv]::CloseOther()

    "[7] 최소화 상태에서 다시 실행 → 복원"
    $mini = [Drv]::Minimize($script:h)
    if (-not $mini) { Tool '최소화하지 못함' }
    else {
        Launch $false
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 6 -and ([Drv]::IsIconic($script:h) -or [Drv]::GetForegroundWindow() -ne $script:h)) { [Drv]::Wait(100) }
        Start-Sleep -Seconds 1
        Mark (-not [Drv]::IsIconic($script:h) -and [Drv]::GetForegroundWindow() -eq $script:h -and (Procs).Count -eq 1) ("최소화 → 다시 실행 → 복원 {0} · 맨 앞 {1} · 프로세스 {2}개 ({3:N1}초)" -f $(if (-not [Drv]::IsIconic($script:h)) { '예' } else { '아니오' }), $(if ([Drv]::GetForegroundWindow() -eq $script:h) { '예' } else { '아니오' }), (Procs).Count, ($sw.ElapsedMilliseconds / 1000))
    }

    "[8] 트레이로 숨긴 상태에서 다시 실행 → 창이 나타남"
    if (-not $tray) { Write-Host "  [건너뜀] 설정의 '닫으면 트레이로'가 꺼져 있어 트레이로 숨길 수 없음 → 켜고 다시 실행하면 확인된다" }
    else {
        [void][Drv]::Fg($script:h)
        [Drv]::SysClose($script:h)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 3 -and [Drv]::Vis($script:h)) { [Drv]::Wait(100) }
        $hidden = -not [Drv]::Vis($script:h) -and (Procs).Count -eq 1
        if (-not $hidden) { Tool '닫기로 트레이에 숨기지 못함' }
        else {
            Launch $false
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.Elapsed.TotalSeconds -lt 6 -and -not ([Drv]::Vis($script:h) -and [Drv]::GetForegroundWindow() -eq $script:h)) { [Drv]::Wait(100) }
            Start-Sleep -Seconds 1
            Mark ([Drv]::Vis($script:h) -and [Drv]::GetForegroundWindow() -eq $script:h -and (Procs).Count -eq 1) ("트레이 → 다시 실행 → 창 보임 {0} · 맨 앞 {1} · 프로세스 {2}개 ({3:N1}초)" -f $(if ([Drv]::Vis($script:h)) { '예' } else { '아니오' }), $(if ([Drv]::GetForegroundWindow() -eq $script:h) { '예' } else { '아니오' }), (Procs).Count, ($sw.ElapsedMilliseconds / 1000))
        }
    }
}

if ($script:tool -eq 0) {
    ""
    "[9] 인덱싱 중에 다시 실행 → 기존 창이 올라오고 창은 하나"
    Stop-Process -Name HdrTracer -Force -ErrorAction SilentlyContinue
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ((Procs).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 100 }
    $tags = @()
    foreach ($f in @(Get-ChildItem -LiteralPath $cacheDir -Filter *.dat -ErrorAction SilentlyContinue)) {
        $fs = [IO.File]::Open($f.FullName, 'Open', 'ReadWrite')
        $b = New-Object byte[] 4; $fs.Position = 4; [void]$fs.Read($b, 0, 4)
        $v = [BitConverter]::ToInt32($b, 0); $nv = if ($v -eq 8) { 7 } else { 8 }
        $fs.Position = 4; $fs.Write([BitConverter]::GetBytes([int]$nv), 0, 4); $fs.Close()
        $tags += "$($f.Name) $v→$nv"
    }
    "  캐시 꼬리표: $(if ($tags) { $tags -join ', ' } else { '캐시 파일 없음' })"
    Launch $false
    $r = WaitStart @() 30
    if (-not $r.Ok) { Mark $false '인덱싱 시험: 첫 실행 창이 뜨지 않음'; [void](Recover) }
    else {
        $script:pidNow = $r.Proc.Id
        [void](Attach $r.Proc.MainWindowHandle)
        Start-Sleep -Seconds 2
        $busy = @()
        foreach ($k in 1..2) {
            $oh = [Drv]::OpenOther(); [void][Drv]::Fg($oh); [Drv]::Wait(300)
            $otherFront = [Drv]::GetForegroundWindow() -eq $oh
            $during = -not [Drv]::SearchEnabled()
            $foot = [Drv]::FooterText()
            Launch $false; Start-Sleep -Seconds 3
            $front = [Drv]::GetForegroundWindow() -eq $script:h
            $n = (Procs).Count; $w = (Wins).Count
            [Drv]::CloseOther()
            if (-not $otherFront) { Tool "다시 실행 ${k}번째 전에 다른 창을 맨 앞에 두지 못함" }
            elseif (-not $during) { Tool "다시 실행 ${k}번째 때 이미 인덱싱이 끝나 있었음 (하단 '$foot')" }
            else { Mark ($front -and $n -eq 1 -and $w -eq 1) ("인덱싱 중 ('{0}') 다른 창을 앞에 둔 채 다시 실행 {1}번째 → 기존 창 맨 앞 {2} · 프로세스 {3}개 · 창 {4}개" -f $foot, $k, $(if ($front) { '예' } else { '아니오' }), $n, $w) }
        }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not [Drv]::SearchEnabled() -and $sw.Elapsed.TotalSeconds -lt 300) { [Drv]::Wait(500) }
        $done = [Drv]::SearchEnabled() -and (Procs).Count -eq 1
        Mark $done ("인덱싱이 끝까지 진행됨 {0} (첫 실행 뒤 {1:N0}초, 하단 '{2}')" -f $(if ($done) { '예' } else { '아니오' }), ((Get-Date) - $r.Proc.StartTime).TotalSeconds, [Drv]::FooterText())
        $tags2 = @(Get-ChildItem -LiteralPath $cacheDir -Filter *.dat -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt $r.Proc.StartTime }).Count
        "  캐시는 앱을 정상 종료할 때 저장된다 (지금까지 다시 저장된 파일 ${tags2}개)"
    }
}

"[정리] 시험 폴더 · 시험 중 검색 기록에 새로 들어간 줄 지우기 · 검색어 되돌림"
Remove-Item -LiteralPath $loadDir -Recurse -Force -ErrorAction SilentlyContinue
if ((Wins).Count -ge 1) {
    [void](Attach (Wins)[0].MainWindowHandle)
    $extra = @(Hist | Where-Object { $h0 -notcontains $_ })
    if ($extra.Count -gt 0) {
        [void][Drv]::Fg($script:h)
        [void][Drv]::SetText(''); [Drv]::Wait(400)
        foreach ($x in $extra) {
            if (-not [Drv]::HistoryOpen($script:pidNow, $script:h)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(700) }
            $row = $null
            for ($k = 0; $k -lt 10 -and -not $row; $k++) { $row = [Drv]::HistoryRow($script:pidNow, $script:h, $x); if (-not $row) { [Drv]::Wait(200) } }
            if ($row) { [Drv]::LeftAt([int](($row[8] + $row[10]) / 2), [int](($row[9] + $row[11]) / 2)); [Drv]::Wait(900) }
        }
        [Drv]::Park()
    }
    [void][Drv]::Fg($script:h)
    if ($h0 -contains $q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) }
    else { [void][Drv]::SetText($q0); "  검색어 '$q0' 는 처음에 기록에 없어서, 기록에 들어가지 않도록 Enter 없이 글자만 되돌림" }
    $h9 = Hist
    Mark ((@($h9 | Sort-Object) -join '|') -eq (@($h0 | Sort-Object) -join '|')) ("검색 기록이 처음과 같다 ({0}→{1}개, 지운 줄: {2})" -f $h0.Count, $h9.Count, $(if ($extra.Count) { $extra -join ', ' } else { '없음' }))
}

""
"[10] 이벤트 뷰어 (응용 프로그램 로그의 HdrTracer 오류 기록)"
$ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $t0.AddDays(-3); Id = 1000, 1002, 1026 } -ErrorAction SilentlyContinue | Where-Object { $_.Message -like '*HdrTracer*' })
$new = @($ev | Where-Object { $_.TimeCreated -ge $t0 })
foreach ($e in $ev) {
    $m = [regex]::Match($e.Message, '(?i)HdrTracer\.exe,?\s*(?:version|버전)\s*:?\s*(\d[\d\.]*)')
    $first = ($e.Message -split "`n" | Where-Object { $_ -match 'Exception|오류|예외|Faulting|hang|중단' } | Select-Object -First 1)
    "  {0:MM-dd HH:mm:ss}  ID {1}  버전 {2}  {3}" -f $e.TimeCreated, $e.Id, $(if ($m.Success) { $m.Groups[1].Value } else { '?' }), $(if ($first) { $first.Trim() } else { '' })
}
if ($ev.Count -eq 0) { "  최근 3일 기록 없음" }
Mark ($new.Count -eq 0) ("이번 실행 중 새 기록 {0}건 (최근 3일 전체 {1}건)" -f $new.Count, $ev.Count)

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 매번 한 번에 뜨고, 곧바로 검색 · 파일 대량 변경 중 검색에도 죽지 않으며, 다시 실행하면 창이 하나로 기존 창이 올라오고, 새 오류 기록이 없다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
