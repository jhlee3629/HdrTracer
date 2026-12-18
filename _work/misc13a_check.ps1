param([string]$Only)
$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

$eap0 = $ErrorActionPreference; $ErrorActionPreference = 'Stop'
try {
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

    public static void HoldClick(int x, int y, int hold)
    {
        SetCursorPos(x, y);
        mouse_event(0x0001, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(20);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(hold);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
    }

    public static int SlotX() { return (int)(ListLeft + ListWidth * 0.35); }
    public static int SlotY(int k) { return (int)(ListTop + RowH * (k + 0.5)); }
    public static int DblTime() { return (int)GetDoubleClickTime(); }

    static AutomationElement ByIdIn(IntPtr h, string id)
    {
        try { return AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { return null; }
    }

    public static IntPtr FindSettings(int pid, IntPtr main)
    {
        foreach (var h in Popups(pid, main)) if (ByIdIn(h, "RemovableCheckBox") != null) return h;
        return IntPtr.Zero;
    }

    public static IntPtr OpenSettings(int pid, IntPtr main, int ms)
    {
        var sw = Stopwatch.StartNew();
        Fg(main);
        Wait(200);
        Ctrl(0xBC);
        while (sw.ElapsedMilliseconds < ms)
        {
            var h = FindSettings(pid, main);
            if (h != IntPtr.Zero) { Wait(400); return h; }
            Wait(100);
        }
        return IntPtr.Zero;
    }

    public static int GetCheck(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return -1; return ((TogglePattern)e.GetCurrentPattern(TogglePattern.Pattern)).Current.ToggleState == ToggleState.On ? 1 : 0; } catch { return -1; }
    }

    public static bool SetCheck(IntPtr h, string id, bool on)
    {
        try
        {
            var e = ByIdIn(h, id);
            if (e == null) return false;
            var tp = (TogglePattern)e.GetCurrentPattern(TogglePattern.Pattern);
            for (int i = 0; i < 3 && (tp.Current.ToggleState == ToggleState.On) != on; i++) { tp.Toggle(); Wait(200); }
            return (tp.Current.ToggleState == ToggleState.On) == on;
        }
        catch { return false; }
    }

    public static string TextOfId(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); return e == null ? "" : e.Current.Name; } catch { return ""; }
    }

    public static bool InvokeIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return false; ((InvokePattern)e.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { return false; }
    }

    public static int[] RectIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return null; var r = e.Current.BoundingRectangle; if (r.IsEmpty) return null; return new int[] { (int)r.Left, (int)r.Top, (int)r.Right, (int)r.Bottom }; } catch { return null; }
    }

    public static string ValueIn(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); return e == null ? null : ((ValuePattern)e.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { return null; }
    }

    public static bool SetValueIn(IntPtr h, string id, string v)
    {
        try { var e = ByIdIn(h, id); ((ValuePattern)e.GetCurrentPattern(ValuePattern.Pattern)).SetValue(v); return true; } catch { return false; }
    }

    public static string FocusInfo()
    {
        try { var f = AutomationElement.FocusedElement; return f.Current.ProcessId + "|" + f.Current.AutomationId + "|" + f.Current.ControlType.ProgrammaticName; } catch { return ""; }
    }

    public static string[] Layout(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    var ct = e.Current.ControlType;
                    if (ct != ControlType.Text && ct != ControlType.CheckBox && ct != ControlType.Edit && ct != ControlType.Button) continue;
                    var r = e.Current.BoundingRectangle;
                    if (r.IsEmpty) continue;
                    res.Add(e.Current.AutomationId + "|" + ct.ProgrammaticName.Replace("ControlType.", "") + "|" + (int)r.Left + "|" + (int)r.Top + "|" + (int)r.Right + "|" + (int)r.Bottom + "|" + e.Current.Name.Replace("|", "/"));
                }
                catch { }
            }
        }
        catch { }
        return res.ToArray();
    }

    public static int[] WinRectOf(IntPtr h) { try { var r = AutomationElement.FromHandle(h).Current.BoundingRectangle; return new int[] { (int)r.Left, (int)r.Top, (int)r.Right, (int)r.Bottom }; } catch { return null; } }

    public static int[] Snap(int x, int y, int w, int ht)
    {
        using (var bmp = new Bitmap(w, ht, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x, y, 0, 0, new Size(w, ht));
            var d = bmp.LockBits(new Rectangle(0, 0, w, ht), System.Drawing.Imaging.ImageLockMode.ReadOnly, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
            var px = new int[w * ht];
            try { for (int yy = 0; yy < ht; yy++) Marshal.Copy(d.Scan0 + yy * d.Stride, px, yy * w, w); } finally { bmp.UnlockBits(d); }
            return px;
        }
    }

    static int Lum(int c) { return (((c >> 16) & 255) + ((c >> 8) & 255) + (c & 255)) / 3; }

    public static string Ring(int[] a, int[] b, int w, int ht)
    {
        var m = new bool[w * ht];
        int l = w, t = ht, r = -1, bo = -1, n = 0, gray = 0;
        for (int i = 0; i < m.Length; i++)
        {
            if (Math.Abs(Lum(a[i]) - Lum(b[i])) <= 40) continue;
            m[i] = true; n++;
            int c = b[i], R = (c >> 16) & 255, G = (c >> 8) & 255, B = c & 255;
            if (Math.Abs(R - G) < 20 && Math.Abs(G - B) < 20) gray++;
            int x = i % w, y = i / w;
            if (x < l) l = x; if (x > r) r = x; if (y < t) t = y; if (y > bo) bo = y;
        }
        if (n == 0) return "0|0|0|0|0|0|0|0|0";
        Func<int, int, bool> at = (x, y) => x >= 0 && y >= 0 && x < w && y < ht && m[y * w + x];
        Func<bool, int, double> side = (horiz, pos) =>
        {
            int hit = 0, tot = 0;
            if (horiz) { for (int x = l; x <= r; x++) { tot++; if (at(x, pos) || at(x, pos + 1) || at(x, pos - 1)) hit++; } }
            else { for (int y = t; y <= bo; y++) { tot++; if (at(pos, y) || at(pos + 1, y) || at(pos - 1, y)) hit++; } }
            return tot == 0 ? 0 : (double)hit / tot;
        };
        return string.Format("{0:F2}|{1:F2}|{2:F2}|{3:F2}|{4}|{5}|{6}|{7}|{8:F2}", side(true, t), side(true, bo), side(false, l), side(false, r), l, t, r - l + 1, bo - t + 1, (double)gray / n);
    }

    public static string LastMenu = "";
    static bool NameIs(string n, string[] cands) { foreach (var c in cands) if (n == c || (n.Length > 0 && n.Replace("_", "").IndexOf(c, StringComparison.OrdinalIgnoreCase) >= 0)) return true; return false; }
    static void Seen(List<string> seen, string n) { if (!string.IsNullOrEmpty(n) && !seen.Contains(n)) seen.Add(n); }

    static AutomationElement Clickable(AutomationElement e)
    {
        var w = TreeWalker.ControlViewWalker; var x = e;
        for (int k = 0; k < 5 && x != null; k++)
        {
            try { var ct = x.Current.ControlType; if (ct == ControlType.MenuItem || ct == ControlType.Button || ct == ControlType.RadioButton || ct == ControlType.ListItem || ct == ControlType.CheckBox) return x; } catch { }
            try { x = w.GetParent(x); } catch { x = null; }
        }
        return e;
    }

    static string ExpState(AutomationElement e)
    {
        try { return ((ExpandCollapsePattern)e.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Current.ExpandCollapseState.ToString(); } catch { return "(펼침 기능 없음)"; }
    }

    public static bool MenuPath(int pid, IntPtr main, string[] path)
    {
        LastMenu = "";
        var b = El("MenuDropdownButton");
        if (b == null) return false;
        try { ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { ClickId("MenuDropdownButton"); }
        AutomationElement cur = WaitMenu(pid, main, 2500);
        if (cur == null) return false;
        for (int i = 0; i < path.Length; i++)
        {
            AutomationElement hit = null;
            var cands = path[i].Split('|');
            var sw = Stopwatch.StartNew();
            var seen = new List<string>();
            int unnamed = 0;
            while (hit == null && sw.ElapsedMilliseconds < 2000)
            {
                var roots = new List<AutomationElement>();
                roots.Add(cur);
                foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
                unnamed = 0;
                foreach (var root in roots)
                {
                    try
                    {
                        foreach (AutomationElement it in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                        {
                            string n = ""; ControlType ct = null;
                            try { n = it.Current.Name; ct = it.Current.ControlType; } catch { continue; }
                            if (ct == ControlType.MenuItem && string.IsNullOrEmpty(n)) unnamed++;
                            if (string.IsNullOrEmpty(n)) continue;
                            Seen(seen, ct == ControlType.MenuItem ? n : ct.ProgrammaticName.Replace("ControlType.", "") + ":" + n);
                            if (NameIs(n, cands)) { hit = Clickable(it); break; }
                        }
                    }
                    catch { }
                    if (hit != null) break;
                }
                if (hit == null) Wait(100);
            }
            if (hit == null) { LastMenu = (i + 1) + "단계 '" + path[i] + "' 없음 · 보인 메뉴 항목: " + (seen.Count == 0 ? "(없음)" : string.Join(" / ", seen.ToArray())) + (unnamed > 0 ? " · 이름 없는 메뉴 항목 " + unnamed + "개" : "") + (i > 0 ? " · 앞 단계 펼침 상태 " + ExpState(cur) : ""); Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(150); Press(0x1B, false); return false; }
            if (i < path.Length - 1)
            {
                try { ((ExpandCollapsePattern)hit.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand(); } catch { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
                Wait(400);
                try { if (((ExpandCollapsePattern)hit.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Current.ExpandCollapseState != ExpandCollapseState.Expanded) { var r2 = hit.Current.BoundingRectangle; LeftAt((int)(r2.Left + r2.Width / 2), (int)(r2.Top + r2.Height / 2)); Wait(400); } } catch { }
                cur = hit;
            }
            else
            {
                bool done = false;
                try { ((InvokePattern)hit.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); done = true; } catch { }
                if (!done) { try { ((SelectionItemPattern)hit.GetCurrentPattern(SelectionItemPattern.Pattern)).Select(); done = true; } catch { } }
                if (!done) { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
            }
        }
        return true;
    }

    public static void ParkCorner() { var wa = Screen.PrimaryScreen.WorkingArea; SetCursorPos(wa.Left + 3, wa.Bottom - 3); }
    [DllImport("user32.dll")] static extern bool RegisterShellHookWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool DeregisterShellHookWindow(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int RegisterWindowMessage(string s);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int PrivateExtractIcons(string file, int idx, int cx, int cy, IntPtr[] icons, int[] ids, int n, int flags);
    [DllImport("user32.dll")] static extern bool DestroyIcon(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr LoadIcon(IntPtr inst, IntPtr name);
    [DllImport("user32.dll", EntryPoint = "GetClassLongPtrW")] static extern IntPtr GetClassLongPtr(IntPtr h, int i);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr FindWindowW(string cls, string title);

    class HookForm : Form
    {
        public int Msg;
        protected override void WndProc(ref Message m)
        {
            if (Msg != 0 && m.Msg == Msg)
            {
                int code = (int)(m.WParam.ToInt64() & 0xFFFF);
                if (code == 0x8006) lock (Flashes) Flashes.Add(HookSw.ElapsedMilliseconds + "|" + m.LParam.ToInt64());
            }
            base.WndProc(ref m);
        }
    }
    static HookForm hook;
    static readonly List<string> Flashes = new List<string>();
    static Stopwatch HookSw = new Stopwatch();

    public static bool HookStart()
    {
        if (hook != null) return true;
        var ready = new ManualResetEvent(false); bool ok = false;
        var t = new Thread(() =>
        {
            try
            {
                hook = new HookForm();
                var hh = hook.Handle;
                hook.Msg = RegisterWindowMessage("SHELLHOOK");
                ok = RegisterShellHookWindow(hh);
            }
            catch { ok = false; }
            ready.Set();
            if (ok) Application.Run();
        });
        t.IsBackground = true; t.SetApartmentState(ApartmentState.STA); t.Start();
        ready.WaitOne(3000);
        HookSw.Restart();
        return ok;
    }

    public static void HookClear() { lock (Flashes) Flashes.Clear(); }

    public static string[] HookFlashes(int pid)
    {
        var res = new List<string>();
        lock (Flashes) foreach (var f in Flashes) { var a = f.Split('|'); var h = new IntPtr(long.Parse(a[1])); if (pid == 0 || PidOf(h) == pid) res.Add(a[0] + "|" + Title(h)); }
        return res.ToArray();
    }

    public static void HookStop()
    {
        if (hook == null) return;
        try { hook.Invoke((MethodInvoker)(() => { DeregisterShellHookWindow(hook.Handle); hook.Close(); Application.ExitThread(); })); } catch { }
        hook = null;
    }

    static int[] IconPx(IntPtr hi, int size)
    {
        using (var ic = Icon.FromHandle(hi))
        using (var bm = ic.ToBitmap())
        using (var b2 = new Bitmap(size, size, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(b2)) { g.Clear(Color.Transparent); g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic; g.DrawImage(bm, 0, 0, size, size); }
            var px = new int[size * size];
            for (int y = 0; y < size; y++) for (int x = 0; x < size; x++) px[y * size + x] = b2.GetPixel(x, y).ToArgb();
            return px;
        }
    }

    static int[] ExeIcon(string exe, int size)
    {
        var hs = new IntPtr[1]; var ids = new int[1];
        if (PrivateExtractIcons(exe, 0, size, size, hs, ids, 1, 0) < 1 || hs[0] == IntPtr.Zero) return null;
        try { return IconPx(hs[0], size); } finally { DestroyIcon(hs[0]); }
    }

    static int[] GenericIcon(int size) { var h = LoadIcon(IntPtr.Zero, new IntPtr(32512)); return h == IntPtr.Zero ? null : IconPx(h, size); }

    static double Diff(int[] a, int[] b)
    {
        double s = 0; int n = 0;
        for (int i = 0; i < a.Length; i++)
        {
            int aa = (a[i] >> 24) & 255, ba = (b[i] >> 24) & 255;
            if (aa < 128 && ba < 128) continue;
            if ((aa < 128) != (ba < 128)) { s += 255; n++; continue; }
            s += (Math.Abs(((a[i] >> 16) & 255) - ((b[i] >> 16) & 255)) + Math.Abs(((a[i] >> 8) & 255) - ((b[i] >> 8) & 255)) + Math.Abs((a[i] & 255) - (b[i] & 255))) / 3.0; n++;
        }
        return n == 0 ? 255 : s / n;
    }

    public static string WinIcon(IntPtr h, string exe)
    {
        var parts = new List<string>();
        int[][] q = { new[] { 1, 0 }, new[] { 0, 0 }, new[] { 2, 0 }, new[] { -14, 1 }, new[] { -34, 1 } };
        string[] nm = { "큰", "작은", "작은2", "클래스", "클래스작은" };
        for (int k = 0; k < q.Length; k++)
        {
            IntPtr hi = IntPtr.Zero;
            if (q[k][1] == 0) { IntPtr r; SendMessageTimeout(h, 0x7Fu, new IntPtr(q[k][0]), IntPtr.Zero, 2u, 1000u, out r); hi = r; }
            else hi = GetClassLongPtr(h, q[k][0]);
            if (hi == IntPtr.Zero) { parts.Add(nm[k] + "=없음"); continue; }
            try
            {
                var a = IconPx(hi, 32); var e = ExeIcon(exe, 32); var g = GenericIcon(32);
                int op = 0; foreach (var c in a) if (((c >> 24) & 255) >= 128) op++;
                parts.Add(string.Format("{0}=있음(불투명 {1}/1024 · exe 아이콘과 차이 {2:F0} · 기본 빈 아이콘과 차이 {3:F0})", nm[k], op, e == null ? -1 : Diff(a, e), g == null ? -1 : Diff(a, g)));
            }
            catch (Exception ex) { parts.Add(nm[k] + "=읽기 실패 " + ex.GetType().Name); }
        }
        return string.Join(" / ", parts.ToArray());
    }

    static double BestMatch(int[] scr, int w, int ht, int[] tpl, int sz)
    {
        if (tpl == null || sz > w || sz > ht) return 255;
        double best = 255;
        for (int oy = 0; oy + sz <= ht; oy++)
            for (int ox = 0; ox + sz <= w; ox++)
            {
                double s = 0; int n = 0;
                for (int y = 0; y < sz && s / Math.Max(1, n) < best + 40; y++)
                    for (int x = 0; x < sz; x++)
                    {
                        int t = tpl[y * sz + x]; if (((t >> 24) & 255) < 200) continue;
                        int c = scr[(oy + y) * w + ox + x];
                        s += (Math.Abs(((t >> 16) & 255) - ((c >> 16) & 255)) + Math.Abs(((t >> 8) & 255) - ((c >> 8) & 255)) + Math.Abs((t & 255) - (c & 255))) / 3.0; n++;
                    }
                if (n > 0 && s / n < best) best = s / n;
            }
        return best;
    }

    public static string MatchAt(string exe, int x, int y, int w, int ht, string save)
    {
        if (w <= 0 || ht <= 0) return "255|255|0";
        var scr = Snap(x, y, w, ht);
        if (!string.IsNullOrEmpty(save))
        {
            try { using (var bm = new Bitmap(w, ht, System.Drawing.Imaging.PixelFormat.Format32bppArgb)) { for (int yy = 0; yy < ht; yy++) for (int xx = 0; xx < w; xx++) bm.SetPixel(xx, yy, Color.FromArgb(scr[yy * w + xx] | unchecked((int)0xFF000000))); bm.Save(save, System.Drawing.Imaging.ImageFormat.Png); } } catch { }
        }
        double be = 255, bg = 255; int bs = 0;
        foreach (int s0 in new[] { 16, 20, 24, 32 })
        {
            int sz = (int)Math.Round(s0 * (Scale > 0 ? Scale : 1));
            double d = BestMatch(scr, w, ht, ExeIcon(exe, sz), sz); if (d < be) { be = d; bs = sz; }
            double d2 = BestMatch(scr, w, ht, GenericIcon(sz), sz); if (d2 < bg) bg = d2;
        }
        return string.Format("{0:F0}|{1:F0}|{2}", be, bg, bs);
    }

    public static int[] TaskbarButton(string part)
    {
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null); if (tw == IntPtr.Zero) return null;
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                string n = ""; try { n = e.Current.Name; } catch { }
                if (!(n == part || n.StartsWith(part + " - "))) continue;
                var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Width < 8) continue;
                return new int[] { (int)r.Left, (int)r.Top, (int)r.Width, (int)r.Height };
            }
        }
        catch { }
        return null;
    }

    public static string TrayNames(string part)
    {
        var res = new List<string>();
        foreach (var cls in new[] { "Shell_TrayWnd", "NotifyIconOverflowWindow", "TopLevelWindowForOverflowXamlIsland" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n.IndexOf(part, StringComparison.OrdinalIgnoreCase) >= 0) res.Add(cls + ":" + e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ":" + n);
                }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }

    public static int[] AltTabItem(string part)
    {
        try
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
            {
                string cls = ""; try { cls = w.Current.ClassName; } catch { }
                if (cls != "XamlExplorerHostIslandWindow" && cls != "MultitaskingViewFrame" && cls != "TaskSwitcherWnd" && cls != "ForegroundStaging") continue;
                foreach (AutomationElement e in w.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n != part) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                    return new int[] { (int)r.Left, (int)r.Top, (int)r.Width, (int)r.Height };
                }
            }
        }
        catch { }
        return null;
    }

    public static string DiagTop()
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement w in AutomationElement.RootElement.FindAll(TreeScope.Children, Condition.TrueCondition))
            {
                string cls = "", n = ""; try { cls = w.Current.ClassName; n = w.Current.Name; } catch { }
                if (cls.IndexOf("Xaml", StringComparison.OrdinalIgnoreCase) < 0 && cls.IndexOf("Task", StringComparison.OrdinalIgnoreCase) < 0 && cls.IndexOf("Multitask", StringComparison.OrdinalIgnoreCase) < 0) continue;
                var items = new List<string>();
                try { foreach (AutomationElement e in w.FindAll(TreeScope.Descendants, Condition.TrueCondition)) { string en = ""; try { en = e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "") + ":" + e.Current.Name; } catch { } if (en.EndsWith(":")) continue; items.Add(en); if (items.Count >= 6) break; } } catch { }
                res.Add(cls + "('" + n + "') [" + string.Join(", ", items.ToArray()) + "]");
            }
        }
        catch { }
        return string.Join(" / ", res.ToArray());
    }

    public static string TaskbarNames()
    {
        var res = new List<string>();
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null); if (tw == IntPtr.Zero) return "(작업 표시줄 창 없음)";
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            { string n = ""; try { n = e.Current.Name; } catch { } if (n.Length > 0) res.Add(n); if (res.Count >= 15) break; }
        }
        catch { }
        return string.Join(" / ", res.ToArray());
    }

    static void KeyX(byte vk, bool down, bool ext) { keybd_event(vk, 0, (ext ? 1u : 0u) | (down ? 0u : 2u), UIntPtr.Zero); }

    public static void WinAltS() { KeyX(0x5B, true, true); KeyX(0x12, true, false); Wait(60); KeyX(0x53, true, false); KeyX(0x53, false, false); Wait(60); KeyX(0x12, false, false); KeyX(0x5B, false, true); }
    public static void AltDown() { KeyX(0x12, true, false); }
    public static void AltUp() { KeyX(0x12, false, false); }
    public static void TapKey(byte vk) { KeyX(vk, true, false); Wait(40); KeyX(vk, false, false); }
    [DllImport("user32.dll", EntryPoint = "RegisterHotKey")] static extern bool HkReg(IntPtr h, int id, uint mods, uint vk);
    [DllImport("user32.dll", EntryPoint = "UnregisterHotKey")] static extern bool HkUnreg(IntPtr h, int id);
    [DllImport("user32.dll", EntryPoint = "GetMessageW")] static extern int HkGetMsg(out HkMsg m, IntPtr h, uint a, uint b);
    [DllImport("user32.dll", EntryPoint = "PostThreadMessageW")] static extern bool HkPost(uint tid, uint msg, IntPtr w, IntPtr l);
    [StructLayout(LayoutKind.Sequential)] struct HkMsg { public IntPtr hwnd; public uint message; public IntPtr wParam; public IntPtr lParam; public uint time; public int x; public int y; }

    static Thread hkThread; static uint hkTid; static int hkOk = -1; static int hkHits;

    public static int HoldHotkey()
    {
        if (hkThread != null) return hkOk;
        hkOk = -1; hkHits = 0;
        var ready = new ManualResetEvent(false);
        hkThread = new Thread(() =>
        {
            hkTid = GetCurrentThreadId();
            HkMsg m;
            hkOk = HkReg(IntPtr.Zero, 0x7A11, 0x0001 | 0x0008 | 0x4000, 0x53) ? 1 : 0;
            ready.Set();
            while (HkGetMsg(out m, IntPtr.Zero, 0, 0) > 0) { if (m.message == 0x0312) hkHits++; }
            if (hkOk == 1) HkUnreg(IntPtr.Zero, 0x7A11);
        });
        hkThread.IsBackground = true; hkThread.Start();
        ready.WaitOne(3000);
        return hkOk;
    }

    public static int HotkeyHits() { return hkHits; }

    public static void ReleaseHotkey()
    {
        if (hkThread == null) return;
        HkPost(hkTid, 0x0012, IntPtr.Zero, IntPtr.Zero);
        hkThread.Join(3000);
        hkThread = null;
    }

    static Form tf; static Thread tfThread; static IntPtr tfH;

    public static IntPtr TestForm(string title)
    {
        if (tf != null) return tfH;
        var ready = new ManualResetEvent(false);
        tfThread = new Thread(() =>
        {
            tf = new Form(); tf.Text = title; tf.StartPosition = FormStartPosition.Manual;
            var wa = Screen.PrimaryScreen.WorkingArea;
            tf.Location = new Point(wa.Left + 80, wa.Top + 80); tf.Size = new Size(560, 340);
            var tb = new TextBox(); tb.Multiline = true; tb.Dock = DockStyle.Fill; tf.Controls.Add(tb);
            tf.Shown += (s, e) => { tfH = tf.Handle; ready.Set(); };
            Application.Run(tf);
        });
        tfThread.IsBackground = true; tfThread.SetApartmentState(ApartmentState.STA); tfThread.Start();
        ready.WaitOne(5000);
        return tfH;
    }

    public static void TestFormClose()
    {
        if (tf == null) return;
        try { tf.Invoke((MethodInvoker)(() => tf.Close())); } catch { }
        tfThread.Join(3000); tf = null; tfH = IntPtr.Zero;
    }

    public static IntPtr FgHwnd() { return GetForegroundWindow(); }
    public static bool Iconic(IntPtr h) { return IsIconic(h); }
    public static void ShowWin(IntPtr h, int cmd) { ShowWindow(h, cmd); }

    public static string SelInfo()
    {
        string fid = "", sel = "", full = "";
        try { var f = AutomationElement.FocusedElement; fid = f.Current.ProcessId + ":" + f.Current.AutomationId; } catch { }
        try { full = ((ValuePattern)SearchEl.GetCurrentPattern(ValuePattern.Pattern)).Current.Value; } catch { }
        try
        {
            var tp = (TextPattern)SearchEl.GetCurrentPattern(TextPattern.Pattern);
            var rs = tp.GetSelection();
            sel = rs.Length > 0 ? rs[0].GetText(-1) : "";
        }
        catch { sel = "(읽지 못함)"; }
        string sid = ""; try { sid = SearchEl.Current.ProcessId + ":" + SearchEl.Current.AutomationId; } catch { }
        return (fid == sid ? "1" : "0") + "|" + fid + "|" + sel.Replace("|", "/") + "|" + full.Replace("|", "/");
    }

    static List<AutomationElement> Level0(AutomationElement cur)
    {
        var res = new List<AutomationElement>();
        foreach (AutomationElement it in cur.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem)))
        {
            try { if (it.Current.IsOffscreen) continue; var r = it.Current.BoundingRectangle; if (r.IsEmpty || r.Height < 4) continue; res.Add(it); } catch { }
        }
        res.Sort((x, y) => { double tx = 0, ty = 0; try { tx = x.Current.BoundingRectangle.Top; ty = y.Current.BoundingRectangle.Top; } catch { } return tx.CompareTo(ty); });
        return res;
    }

    static AutomationElement MenuOpen(int pid, IntPtr main)
    {
        menuPid = pid; menuMain = main;
        var b = El("MenuDropdownButton"); if (b == null) return null;
        try { ((InvokePattern)b.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); } catch { ClickId("MenuDropdownButton"); }
        return WaitMenu(pid, main, 2500);
    }

    static int menuPid; static IntPtr menuMain;
    static void MenuClose() { for (int i = 0; i < 3 && Popups(menuPid, menuMain).Count > 0; i++) { Press(0x1B, false); Wait(200); } }
    public static bool MenuOpenOnly(int pid, IntPtr main) { return MenuOpen(pid, main) != null; }
    public static void MenuCloseOld() { Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(150); Press(0x1B, false); Wait(200); }
    public static int PopupCount(int pid, IntPtr main) { return Popups(pid, main).Count; }

    static List<string> NamesIn(int pid, IntPtr main, AutomationElement cur)
    {
        var res = new List<string>();
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; double t = 0; try { n = e.Current.Name; t = e.Current.BoundingRectangle.Top; } catch { continue; }
                    if (string.IsNullOrEmpty(n)) continue;
                    res.Add(n + "\t" + (int)t);
                }
            }
            catch { }
        }
        return res;
    }

    public static string[] MenuTop(int pid, IntPtr main)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var res = new List<string>();
        foreach (var it in Level0(cur)) { string n = ""; try { n = it.Current.Name; } catch { } if (string.IsNullOrEmpty(n)) { try { var tx = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (tx != null) n = tx.Current.Name; } catch { } } res.Add(n); }
        MenuClose();
        return res.ToArray();
    }

    static bool Expand(AutomationElement it)
    {
        try { ((ExpandCollapsePattern)it.GetCurrentPattern(ExpandCollapsePattern.Pattern)).Expand(); } catch { var r = it.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
        Wait(600);
        return true;
    }

    static void Activate(AutomationElement hit)
    {
        bool done = false;
        try { ((InvokePattern)hit.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); done = true; } catch { }
        if (!done) { try { ((SelectionItemPattern)hit.GetCurrentPattern(SelectionItemPattern.Pattern)).Select(); done = true; } catch { } }
        if (!done) { var r = hit.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); }
    }

    public static bool MenuIdx(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        Activate(l0[idx]); return true;
    }

    public static string[] SubNames(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return new string[0]; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var items = new List<KeyValuePair<int, string>>(); var seen = new HashSet<string>();
        foreach (var s in NamesIn(pid, main, cur)) { var a = s.Split('\t'); if (before.Contains(a[0]) || seen.Contains(a[0])) continue; seen.Add(a[0]); items.Add(new KeyValuePair<int, string>(int.Parse(a[1]), a[0])); }
        items.Sort((a, b) => a.Key.CompareTo(b.Key));
        MenuClose();
        var res = new List<string>(); foreach (var kv in items) res.Add(kv.Value);
        return res.ToArray();
    }

    public static bool MenuSub(int pid, IntPtr main, int idx, string name)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        Expand(l0[idx]);
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; try { n = e.Current.Name; } catch { continue; }
                    if (n != name) continue;
                    var c = Clickable(e);
                    try { if (Automation.Compare(c, l0[idx])) continue; } catch { }
                    Activate(c); return true;
                }
            }
            catch { }
        }
        MenuClose(); return false;
    }

    static List<KeyValuePair<int, AutomationElement>> LangGroups(int pid, IntPtr main, AutomationElement cur, HashSet<string> before)
    {
        var all = new List<KeyValuePair<int, AutomationElement>>();
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    string n = ""; int t = 0; try { n = e.Current.Name; if (e.Current.IsOffscreen) continue; t = (int)e.Current.BoundingRectangle.Top; } catch { continue; }
                    if (string.IsNullOrEmpty(n) || before.Contains(n) || n == "\u2713" || n.Trim().Length < 2) continue;
                    all.Add(new KeyValuePair<int, AutomationElement>(t, e));
                }
            }
            catch { }
        }
        all.Sort((x, y) => x.Key.CompareTo(y.Key));
        var res = new List<KeyValuePair<int, AutomationElement>>();
        foreach (var kv in all) { if (res.Count > 0 && Math.Abs(res[res.Count - 1].Key - kv.Key) <= 6) continue; res.Add(kv); }
        return res;
    }

    public static string[] LangRows(int pid, IntPtr main, int idx)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return new string[0];
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return new string[0]; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var g = LangGroups(pid, main, cur, before);
        var res = new List<string>(); foreach (var kv in g) { string n = ""; try { n = kv.Value.Current.Name; } catch { } res.Add(n); }
        MenuClose();
        return res.ToArray();
    }

    public static bool LangPick(int pid, IntPtr main, int idx, int k)
    {
        var cur = MenuOpen(pid, main); if (cur == null) return false;
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return false; }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var g = LangGroups(pid, main, cur, before);
        if (k < 0 || k >= g.Count) { MenuClose(); return false; }
        Activate(Clickable(g[k].Value)); return true;
    }

    public static IntPtr NewPopup(int pid, IntPtr main, IntPtr[] before)
    {
        var set = new HashSet<IntPtr>(before);
        foreach (var h in Popups(pid, main)) if (!set.Contains(h)) return h;
        return IntPtr.Zero;
    }

    public static IntPtr[] PopupArr(int pid, IntPtr main) { return Popups(pid, main).ToArray(); }

    public static int[] TrayIcon(string part, bool openOverflow)
    {
        foreach (var cls in new[] { "Shell_TrayWnd", "TopLevelWindowForOverflowXamlIsland", "NotifyIconOverflowWindow" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero || !IsWindowVisible(tw)) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                {
                    string n = ""; try { n = e.Current.Name; } catch { }
                    if (n.IndexOf(part, StringComparison.OrdinalIgnoreCase) < 0) continue;
                    try { if (e.Current.IsOffscreen) continue; } catch { }
                    if (n.IndexOf("실행 중인 창") >= 0 || n.IndexOf("running window", StringComparison.OrdinalIgnoreCase) >= 0 || n.StartsWith(part + " - ")) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Width < 4) continue;
                    return new int[] { (int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2), cls == "Shell_TrayWnd" ? 0 : 1 };
                }
            }
            catch { }
        }
        if (!openOverflow) return null;
        try
        {
            var tw = FindWindowW("Shell_TrayWnd", null);
            foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                string n = ""; try { n = e.Current.Name; } catch { }
                if (n.IndexOf("숨겨진 아이콘") < 0 && n.IndexOf("Hidden Icons", StringComparison.OrdinalIgnoreCase) < 0 && n.IndexOf("hidden icons", StringComparison.OrdinalIgnoreCase) < 0) continue;
                var r = e.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); Wait(900);
                return TrayIcon(part, false);
            }
        }
        catch { }
        return null;
    }

    public static string TrayDiag()
    {
        var res = new List<string>();
        foreach (var cls in new[] { "Shell_TrayWnd", "TopLevelWindowForOverflowXamlIsland" })
        {
            try
            {
                var tw = FindWindowW(cls, null); if (tw == IntPtr.Zero) continue;
                foreach (AutomationElement e in AutomationElement.FromHandle(tw).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                { string n = ""; try { n = e.Current.Name; } catch { } if (n.Length > 0) res.Add(n); if (res.Count > 30) break; }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }
    public static string InkInfo(int x, int y, int w, int ht)
    {
        if (w <= 0 || ht <= 0) return "0|0|0|0|0|0";
        var px = Snap(x, y, w, ht);
        var cnt = new Dictionary<int, int>();
        foreach (var c in px) { int k = c & 0xF0F0F0; int v; cnt.TryGetValue(k, out v); cnt[k] = v + 1; }
        int bgk = 0, best = -1; foreach (var kv in cnt) if (kv.Value > best) { best = kv.Value; bgk = kv.Key; }
        int br = (bgk >> 16) & 255, bgc = (bgk >> 8) & 255, bb = bgk & 255;
        int l = w, t = ht, r = -1, bo = -1;
        var rowInk = new bool[ht]; var rowL = new int[ht]; var rowR = new int[ht];
        for (int yy = 0; yy < ht; yy++)
        {
            rowL[yy] = w; rowR[yy] = -1;
            for (int xx = 0; xx < w; xx++)
            {
                int c = px[yy * w + xx];
                int d = Math.Abs(((c >> 16) & 255) - br) + Math.Abs(((c >> 8) & 255) - bgc) + Math.Abs((c & 255) - bb);
                if (d < 96) continue;
                rowInk[yy] = true; if (xx < rowL[yy]) rowL[yy] = xx; if (xx > rowR[yy]) rowR[yy] = xx;
                if (xx < l) l = xx; if (xx > r) r = xx; if (yy < t) t = yy; if (yy > bo) bo = yy;
            }
        }
        if (r < 0) return "0|0|0|0|0|0";
        int lines = 0, sum = 0, gap = 9, ll = w, lr = -1;
        for (int yy = 0; yy <= ht; yy++)
        {
            bool ink = yy < ht && rowInk[yy];
            if (ink) { if (gap >= 2 && lr >= 0) { lines++; sum += lr - ll + 1; ll = w; lr = -1; } gap = 0; if (rowL[yy] < ll) ll = rowL[yy]; if (rowR[yy] > lr) lr = rowR[yy]; }
            else gap++;
        }
        if (lr >= 0) { lines++; sum += lr - ll + 1; }
        return (x + l) + "|" + (y + t) + "|" + (x + r) + "|" + (y + bo) + "|" + lines + "|" + sum;
    }

    public static string FontOf(IntPtr h, string id)
    {
        try
        {
            var e = ByIdIn(h, id);
            var tp = (TextPattern)e.GetCurrentPattern(TextPattern.Pattern);
            var n = tp.DocumentRange.GetAttributeValue(TextPattern.FontNameAttribute);
            var s = tp.DocumentRange.GetAttributeValue(TextPattern.FontSizeAttribute);
            return n + "|" + Convert.ToDouble(s);
        }
        catch { return ""; }
    }

    public static int MeasureW(string text, string font, double pt)
    {
        try { using (var f = new Font(font, (float)pt)) return TextRenderer.MeasureText(text, f, Size.Empty, TextFormatFlags.NoPadding | TextFormatFlags.SingleLine).Width; } catch { return -1; }
    }
    public static void RightClickAt(int x, int y) { SetCursorPos(x, y); Wait(60); mouse_event(0x0008, 0, 0, 0, UIntPtr.Zero); Wait(40); mouse_event(0x0010, 0, 0, 0, UIntPtr.Zero); }

    public static string[] TrayItems(int pid, IntPtr main)
    {
        var res = new List<KeyValuePair<double, string>>();
        foreach (var h in WinsOfPid(pid))
        {
            if (h == main) continue;
            try
            {
                foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem)))
                {
                    try
                    {
                        if (e.Current.IsOffscreen) continue;
                        var r = e.Current.BoundingRectangle; if (r.IsEmpty || r.Height < 4) continue;
                        res.Add(new KeyValuePair<double, string>(r.Left * 0.001 + r.Top * 10, e.Current.Name + "\t" + (e.Current.IsEnabled ? "1" : "0") + "\t" + (int)(r.Left + r.Width / 2) + "\t" + (int)(r.Top + r.Height / 2) + "\t" + (int)r.Left));
                    }
                    catch { }
                }
            }
            catch { }
        }
        res.Sort((a, b) => a.Key.CompareTo(b.Key));
        var o = new List<string>(); var seen = new HashSet<string>();
        foreach (var kv in res) { var f = kv.Value.Split('\t'); string key = f[0] + "|" + f[2] + "|" + f[3]; if (seen.Contains(key)) continue; seen.Add(key); o.Add(kv.Value); }
        return o.ToArray();
    }

    public static string HistoryTexts(int pid, IntPtr main)
    {
        var res = new List<string>();
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var list = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (list == null) continue;
                foreach (AutomationElement it in list.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
                {
                    var parts = new List<string>();
                    foreach (AutomationElement t in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text))) { try { parts.Add(t.Current.Name); } catch { } }
                    int nb = 0; try { nb = it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)).Count; } catch { }
                    res.Add(string.Join(" ", parts.ToArray()) + "(단추 " + nb + ")");
                }
            }
            catch { }
        }
        return string.Join(" / ", res.ToArray());
    }

    public static bool OverflowOpen() { var h = FindWindowW("TopLevelWindowForOverflowXamlIsland", null); return h != IntPtr.Zero && IsWindowVisible(h); }
    public static string[] LangGeo(int pid, IntPtr main, int idx)
    {
        var res = new List<string>();
        var cur = MenuOpen(pid, main); if (cur == null) return res.ToArray();
        var l0 = Level0(cur); if (idx < 0 || idx >= l0.Count) { MenuClose(); return res.ToArray(); }
        var before = new HashSet<string>(); foreach (var s in NamesIn(pid, main, cur)) before.Add(s.Split('\t')[0]);
        Expand(l0[idx]);
        var roots = new List<AutomationElement>(); roots.Add(cur);
        foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
        var seen = new HashSet<string>();
        foreach (var root in roots)
        {
            try
            {
                foreach (AutomationElement e in root.FindAll(TreeScope.Descendants, Condition.TrueCondition))
                {
                    try
                    {
                        string n = e.Current.Name; if (string.IsNullOrEmpty(n) || before.Contains(n) || e.Current.IsOffscreen) continue;
                        var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                        string t = e.Current.ControlType.ProgrammaticName.Replace("ControlType.", "");
                        string line = t + "\t" + n + "\t" + (int)r.Left + "\t" + (int)r.Top + "\t" + (int)r.Right + "\t" + (int)r.Bottom;
                        if (seen.Add(line)) res.Add(line);
                    }
                    catch { }
                }
            }
            catch { }
        }
        MenuClose();
        return res.ToArray();
    }

    public static string[] ContextNames(int pid, IntPtr main, int slot)
    {
        var res = new List<string>();
        RightSlot(slot);
        var m = WaitMenu(pid, main, 2500);
        if (m != null)
        {
            try { foreach (AutomationElement it in m.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem))) { string n = ""; try { n = it.Current.Name; } catch { } if (string.IsNullOrEmpty(n)) { try { var tx = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (tx != null) n = tx.Current.Name; } catch { } } if (!string.IsNullOrEmpty(n)) res.Add(n); } } catch { }
        }
        menuPid = pid; menuMain = main; MenuClose();
        return res.ToArray();
    }

    public static string[] AllTexts(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    if (e.Current.IsOffscreen) continue;
                    var ct = e.Current.ControlType;
                    if (ct == ControlType.ListItem || ct == ControlType.DataItem) continue;
                    string n = e.Current.Name; if (string.IsNullOrEmpty(n)) continue;
                    var r = e.Current.BoundingRectangle; if (r.IsEmpty) continue;
                    res.Add(ct.ProgrammaticName.Replace("ControlType.", "") + "\t" + e.Current.AutomationId + "\t" + (int)r.Left + "\t" + (int)r.Top + "\t" + (int)r.Right + "\t" + (int)r.Bottom + "\t" + n.Replace("\t", " ").Replace("\r", " ").Replace("\n", " "));
                }
                catch { }
            }
        }
        catch { }
        return res.ToArray();
    }
    public static string HelpOf(IntPtr h, string id)
    {
        try { var e = ByIdIn(h, id); if (e == null) return null; return e.Current.HelpText ?? ""; } catch { return null; }
    }

    public static string[] ButtonTips(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                try { if (b.Current.IsOffscreen) continue; var t = b.Current.HelpText; if (string.IsNullOrEmpty(t)) continue; res.Add(b.Current.AutomationId + "\t" + t.Replace("\t", " ").Replace("\n", " ")); } catch { }
            }
        }
        catch { }
        return res.ToArray();
    }

    public static string[] HistoryTips(int pid, IntPtr main)
    {
        var res = new List<string>();
        foreach (var h in Popups(pid, main))
        {
            try
            {
                var list = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, "HistoryList"));
                if (list == null) continue;
                var it = list.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
                if (it == null) continue;
                var bl = new List<KeyValuePair<double, string>>();
                foreach (AutomationElement b in it.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
                { try { bl.Add(new KeyValuePair<double, string>(b.Current.BoundingRectangle.Left, b.Current.HelpText ?? "")); } catch { } }
                bl.Sort((x, y) => x.Key.CompareTo(y.Key));
                foreach (var kv in bl) res.Add(kv.Value);
                return res.ToArray();
            }
            catch { }
        }
        return res.ToArray();
    }

    public static bool CtxClick(int pid, IntPtr main, int slot, string id)
    {
        RightSlot(slot);
        var m = WaitMenu(pid, main, 2500);
        if (m == null) return false;
        AutomationElement it = null;
        try { it = m.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { }
        if (it == null) { menuPid = pid; menuMain = main; MenuClose(); return false; }
        try { ((InvokePattern)it.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { var r = it.Current.BoundingRectangle; LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); return true; }
    }

    public static string[] DlgButtons(IntPtr h)
    {
        var bl = new List<KeyValuePair<double, string>>();
        try { foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button))) { try { if (b.Current.IsOffscreen) continue; bl.Add(new KeyValuePair<double, string>(b.Current.BoundingRectangle.Left, b.Current.Name + "\t" + b.Current.AutomationId)); } catch { } } } catch { }
        bl.Sort((x, y) => x.Key.CompareTo(y.Key));
        var res = new List<string>(); foreach (var kv in bl) res.Add(kv.Value);
        return res.ToArray();
    }

    public static bool DlgPress(IntPtr h, int index)
    {
        var bl = new List<KeyValuePair<double, AutomationElement>>();
        try { foreach (AutomationElement b in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button))) { try { if (b.Current.IsOffscreen) continue; bl.Add(new KeyValuePair<double, AutomationElement>(b.Current.BoundingRectangle.Left, b)); } catch { } } } catch { }
        bl.Sort((x, y) => x.Key.CompareTo(y.Key));
        if (index < 0 || index >= bl.Count) return false;
        try { ((InvokePattern)bl[index].Value.GetCurrentPattern(InvokePattern.Pattern)).Invoke(); return true; } catch { return false; }
    }
    public static string FocusNow()
    {
        try { var f = AutomationElement.FocusedElement; var c = f.Current; var r = c.BoundingRectangle; return c.ProcessId + "|" + c.AutomationId + "|" + c.ControlType.ProgrammaticName.Replace("ControlType.", "") + "|" + (c.Name ?? "") + "|" + (r.IsEmpty ? "" : ((int)r.Left + "," + (int)r.Top + "," + (int)r.Right + "," + (int)r.Bottom)); } catch { return ""; }
    }

    public static string[] DlgBtnRects(IntPtr h)
    {
        var bl = new List<KeyValuePair<double, string>>();
        try
        {
            var root = AutomationElement.FromHandle(h);
            var texts = new List<System.Windows.Rect>();
            foreach (AutomationElement t in root.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text))) { try { var tr = t.Current.BoundingRectangle; if (!tr.IsEmpty) texts.Add(tr); } catch { } }
            foreach (AutomationElement b in root.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Button)))
            {
                try
                {
                    var c = b.Current; if (c.IsOffscreen) continue; var r = c.BoundingRectangle; if (r.IsEmpty) continue;
                    string tx = "";
                    foreach (var tr in texts) if (r.Contains(tr)) { tx = (int)tr.Left + "," + (int)tr.Top + "," + (int)tr.Right + "," + (int)tr.Bottom; break; }
                    bl.Add(new KeyValuePair<double, string>(r.Left, c.Name + "|" + c.AutomationId + "|" + (int)r.Left + "|" + (int)r.Top + "|" + (int)r.Right + "|" + (int)r.Bottom + "|" + tx));
                }
                catch { }
            }
        }
        catch { }
        bl.Sort((x, y) => x.Key.CompareTo(y.Key));
        var res = new List<string>(); foreach (var kv in bl) res.Add(kv.Value);
        return res.ToArray();
    }

    public static string RingIn(int L, int T, int R, int B)
    {
        int w = R - L, ht = B - T; if (w < 10 || ht < 10) return "0|0|0|0";
        var px = Snap(L, T, w, ht); int d = (int)Math.Round(2 * Scale);
        var cnt = new Dictionary<int, int>();
        for (int y = d + 3; y < ht - d - 3; y++) for (int x = d + 3; x < w - d - 3; x++) { int c = px[y * w + x] & 0xFFFFFF; int v; cnt.TryGetValue(c, out v); cnt[c] = v + 1; }
        int bg = 0, bn = -1; foreach (var kv in cnt) if (kv.Value > bn) { bn = kv.Value; bg = kv.Key; }
        int bl = (((bg >> 16) & 255) + ((bg >> 8) & 255) + (bg & 255)) / 3;
        Func<int, int, bool> lit = (x, y) => { if (x < 0 || y < 0 || x >= w || y >= ht) return false; int c = px[y * w + x]; int l = (((c >> 16) & 255) + ((c >> 8) & 255) + (c & 255)) / 3; return l - bl >= 35; };
        double[] f = new double[4];
        for (int o = d - 1; o <= d + 1; o++)
        {
            int[] h = new int[4], n = new int[4];
            for (int x = d + 3; x <= w - d - 4; x++) { n[0]++; if (lit(x, o)) h[0]++; n[1]++; if (lit(x, ht - 1 - o)) h[1]++; }
            for (int y = d + 3; y <= ht - d - 4; y++) { n[2]++; if (lit(o, y)) h[2]++; n[3]++; if (lit(w - 1 - o, y)) h[3]++; }
            for (int k = 0; k < 4; k++) { double v = n[k] > 0 ? (double)h[k] / n[k] : 0; if (v > f[k]) f[k] = v; }
        }
        return f[0].ToString("0.00") + "|" + f[1].ToString("0.00") + "|" + f[2].ToString("0.00") + "|" + f[3].ToString("0.00");
    }

    public static string ModeIn(int L, int T, int R, int B, int inset)
    {
        int x = L + inset, y = T + inset, w = R - L - 2 * inset, ht = B - T - 2 * inset; if (w < 2 || ht < 2) return "0|0|0";
        var px = Snap(x, y, w, ht); var cnt = new Dictionary<int, int>();
        foreach (var c0 in px) { int c = c0 & 0xFFFFFF; int v; cnt.TryGetValue(c, out v); cnt[c] = v + 1; }
        int best = 0, bn = -1; foreach (var kv in cnt) if (kv.Value > bn) { bn = kv.Value; best = kv.Key; }
        return ((best >> 16) & 255) + "|" + ((best >> 8) & 255) + "|" + (best & 255);
    }

    public static string CtxMouse(int pid, IntPtr main, int slot, string id)
    {
        RightSlot(slot);
        var m = WaitMenu(pid, main, 3000);
        if (m == null) return "메뉴 안 열림";
        AutomationElement it = null; var sw = Stopwatch.StartNew();
        while (it == null && sw.ElapsedMilliseconds < 2000) { try { it = m.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); } catch { } if (it == null) Wait(100); }
        if (it == null) { menuPid = pid; menuMain = main; MenuClose(); return "항목 못 찾음"; }
        var r = it.Current.BoundingRectangle; MoveTo((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); Wait(250); LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
        return "ok";
    }

    public static string MenuMouse(int pid, IntPtr main, string part)
    {
        var b = El("MenuDropdownButton"); if (b == null) return "메뉴 버튼 없음";
        var br = b.Current.BoundingRectangle; LeftAt((int)(br.Left + br.Width / 2), (int)(br.Top + br.Height / 2));
        var m = WaitMenu(pid, main, 3000); if (m == null) return "메뉴 안 열림";
        var sw = Stopwatch.StartNew();
        while (sw.ElapsedMilliseconds < 2000)
        {
            var roots = new List<AutomationElement>(); roots.Add(m); foreach (var pop in Popups(pid, main)) { try { roots.Add(AutomationElement.FromHandle(pop)); } catch { } }
            foreach (var root in roots)
            {
                try
                {
                    foreach (AutomationElement it in root.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.MenuItem)))
                    {
                        string n = ""; try { n = it.Current.Name; } catch { }
                        if (string.IsNullOrEmpty(n)) { try { var tx = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (tx != null) n = tx.Current.Name; } catch { } }
                        if (n.IndexOf(part, StringComparison.OrdinalIgnoreCase) < 0) continue;
                        var r = it.Current.BoundingRectangle; MoveTo((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2)); Wait(250); LeftAt((int)(r.Left + r.Width / 2), (int)(r.Top + r.Height / 2));
                        return "ok";
                    }
                }
                catch { }
            }
            Wait(100);
        }
        menuPid = pid; menuMain = main; MenuClose(); return "항목 못 찾음";
    }
    public static string[] ListSel()
    {
        var res = new List<string>();
        try
        {
            int i = 0;
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                try
                {
                    object p; if (it.TryGetCurrentPattern(SelectionItemPattern.Pattern, out p) && ((SelectionItemPattern)p).Current.IsSelected)
                    {
                        var r = it.Current.BoundingRectangle; string n = it.Current.Name;
                        if (string.IsNullOrEmpty(n)) { var t = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (t != null) n = t.Current.Name; }
                        res.Add(i + "|" + n + "|" + (int)r.Left + "|" + (int)r.Top + "|" + (int)r.Right + "|" + (int)r.Bottom);
                    }
                }
                catch { }
                i++;
            }
        }
        catch { }
        return res.ToArray();
    }

    public static string RowNames(int max)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement it in ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem)))
            {
                string n = ""; try { n = it.Current.Name; if (string.IsNullOrEmpty(n)) { var t = it.FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.Text)); if (t != null) n = t.Current.Name; } } catch { }
                res.Add(n); if (res.Count >= max) break;
            }
        }
        catch { }
        return string.Join(",", res.ToArray());
    }
    public static string SaveShot(int x, int y, int w, int ht, string path, int edgeX)
    {
        var px = Snap(x, y, w, ht);
        using (var bm = new Bitmap(w, ht, System.Drawing.Imaging.PixelFormat.Format32bppArgb))
        {
            for (int yy = 0; yy < ht; yy++) for (int xx = 0; xx < w; xx++) bm.SetPixel(xx, yy, Color.FromArgb(px[yy * w + xx] | unchecked((int)0xFF000000)));
            using (var big = new Bitmap(w * 3, ht * 3))
            {
                using (var g = Graphics.FromImage(big)) { g.InterpolationMode = System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor; g.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.Half; g.DrawImage(bm, 0, 0, w * 3, ht * 3); using (var pen = new Pen(Color.Red)) g.DrawLine(pen, (edgeX - x) * 3, 0, (edgeX - x) * 3, ht * 3); }
                big.Save(path, System.Drawing.Imaging.ImageFormat.Png);
            }
        }
        return "ok";
    }
    public static string[] RowCells(int row)
    {
        var res = new List<KeyValuePair<double, string>>();
        try
        {
            var items = ListEl.FindAll(TreeScope.Children, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ListItem));
            if (items.Count <= row) return new string[0];
            foreach (AutomationElement e in items[row].FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    var c = e.Current; if (c.ControlType != ControlType.Text && c.ControlType != ControlType.Image) continue;
                    var r = c.BoundingRectangle; if (r.IsEmpty || r.Width < 1) continue;
                    res.Add(new KeyValuePair<double, string>(r.Left, c.ControlType.ProgrammaticName.Replace("ControlType.", "") + "|" + (int)r.Left + "|" + (int)r.Right + "|" + (c.Name ?? "")));
                }
                catch { }
            }
        }
        catch { }
        res.Sort((x, y) => x.Key.CompareTo(y.Key));
        var o = new List<string>(); foreach (var kv in res) o.Add(kv.Value);
        return o.ToArray();
    }

    public static string[] HdrRects(IntPtr h)
    {
        var res = new List<string>();
        foreach (var id in new string[] { "HdrDrive", "HdrName", "HdrPath", "HdrSize", "HdrDate" })
        {
            try { var e = AutomationElement.FromHandle(h).FindFirst(TreeScope.Descendants, new PropertyCondition(AutomationElement.AutomationIdProperty, id)); if (e == null) continue; var r = e.Current.BoundingRectangle; res.Add(id + "|" + (int)r.Left + "|" + (int)r.Right); } catch { }
        }
        return res.ToArray();
    }

    public static string[] DlgTextRects(IntPtr h)
    {
        var res = new List<string>();
        try
        {
            foreach (AutomationElement e in AutomationElement.FromHandle(h).FindAll(TreeScope.Descendants, Condition.TrueCondition))
            {
                try
                {
                    var c = e.Current; if (c.ControlType != ControlType.Text && c.ControlType != ControlType.Button && c.ControlType != ControlType.ListItem) continue;
                    if (c.IsOffscreen) continue; var r = c.BoundingRectangle; if (r.IsEmpty) continue;
                    res.Add(c.ControlType.ProgrammaticName.Replace("ControlType.", "") + "|" + (int)r.Left + "|" + (int)r.Top + "|" + (int)r.Right + "|" + (int)r.Bottom + "|" + (c.Name ?? "").Replace("|", "/").Replace("\n", " "));
                }
                catch { }
            }
        }
        catch { }
        return res.ToArray();
    }

    public static int VScroll()
    {
        try
        {
            object p; if (ListEl.TryGetCurrentPattern(ScrollPattern.Pattern, out p)) return ((ScrollPattern)p).Current.VerticallyScrollable ? 1 : 0;
            foreach (AutomationElement e in ListEl.FindAll(TreeScope.Descendants, new PropertyCondition(AutomationElement.ControlTypeProperty, ControlType.ScrollBar)))
            { try { if (e.Current.Orientation == OrientationType.Vertical && !e.Current.IsOffscreen) return 1; } catch { } }
            return 0;
        }
        catch { return -1; }
    }
}
'@
}
catch {
    $ErrorActionPreference = $eap0
    Write-Host "[스크립트 문제] 스크립트 안의 C# 부분이 컴파일되지 않아 시작하지 않음 - 이 출력을 보내 주세요"
    @($_.Exception.Message -split "`r?`n" | Where-Object { $_ -match 'error|오류|형식|\.cs\(' } | Select-Object -First 5) | ForEach-Object { Write-Host "    $_" }
    return
}
$ErrorActionPreference = $eap0
if (-not ('Drv' -as [type])) { Write-Host "[스크립트 문제] Drv 형식을 불러오지 못해 시작하지 않음"; return }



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

function NMs {
    $a = @()
    for ($i = 0; $i -lt 5; $i++) {
        [void][Drv]::SetSearch('')
        [Drv]::Wait(400)
        [void][Drv]::SetSearch('n')
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 8000 -and [Drv]::FooterText() -notmatch '개 결과 \((\d+)ms\)') { [Drv]::Wait(30) }
        $m = [regex]::Match([Drv]::FooterText(), '\((\d+)ms\)'); if ($m.Success) { $a += [int]$m.Groups[1].Value }
        [Drv]::Wait(300)
    }
    [void](CloseHist)
    $s = @($a | Sort-Object); if ($s.Count -eq 0) { return -1 }; return $s[[int][math]::Floor(($s.Count - 1) / 2)]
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
            $script:hwnd = $x.MainWindowHandle; $script:pid0 = $x.Id
            [Drv]::SetMain($x.MainWindowHandle)
            $s2 = [Diagnostics.Stopwatch]::StartNew()
            do { [Drv]::Init($x.MainWindowHandle); if ([Drv]::SearchEl -and [Drv]::Footer) { return $x }; [Drv]::Wait(150) } while ($s2.ElapsedMilliseconds -lt 10000)
            return $null
        }
        Start-Sleep -Milliseconds 100
    }
    return $null
}
function Recycle([string]$path) { [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($path, [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs, [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin) }
function BinItem([string]$path) {
    $d = Split-Path $path -Parent; $n = Split-Path $path -Leaf
    try {
        $sh = New-Object -ComObject Shell.Application
        foreach ($it in @($sh.NameSpace(10).Items())) {
            $from = $null; try { $from = $it.ExtendedProperty('System.Recycle.DeletedFrom') } catch { }
            if ($from -and $from.TrimEnd('\') -eq $d.TrimEnd('\') -and ($it.Name -eq $n -or $it.Name -eq [IO.Path]::GetFileNameWithoutExtension($n))) { return $it }
        }
    } catch { }
    return $null
}
function Restore([string]$path) {
    $it = BinItem $path
    if (-not $it) { return '휴지통에 없음' }
    $rp = $it.Path
    try { $it.InvokeVerb('undelete') } catch { }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 4000 -and -not (Test-Path -LiteralPath $path)) { [Drv]::Wait(100) }
    if (Test-Path -LiteralPath $path) { return '휴지통의 복원 명령' }
    try {
        Move-Item -LiteralPath $rp -Destination $path -Force -ErrorAction Stop
        $ip = Join-Path (Split-Path $rp -Parent) ('$I' + (Split-Path $rp -Leaf).Substring(2))
        Remove-Item -LiteralPath $ip -Force -ErrorAction SilentlyContinue
        return '휴지통 파일을 원래 자리로 옮김'
    } catch { return "복원 실패: $($_.Exception.Message)" }
}

function WaitReady2([double]$limit) {
    $sw = [Diagnostics.Stopwatch]::StartNew(); $banner = $false
    while ($sw.Elapsed.TotalSeconds -lt $limit) {
        $shown = [Drv]::Shown('StatusText'); if ($shown) { $banner = $true }
        if ([Drv]::SearchEnabled() -and -not $shown -and ($banner -or $sw.Elapsed.TotalSeconds -gt 3)) { break }
        [Drv]::Wait(100)
    }
    return [pscustomobject]@{ Ready = ([Drv]::SearchEnabled() -and -not [Drv]::Shown('StatusText')); Banner = $banner; Sec = [math]::Round($sw.Elapsed.TotalSeconds, 1) }
}

function J { for ($i = 0; $i -lt 10; $i++) { try { return (Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop) } catch { Start-Sleep -Milliseconds 200 } }; return $null }
function JKey([string]$pat) { $j = J; if (-not $j) { return $null }; $pr = @($j.PSObject.Properties | Where-Object { $_.Name -match $pat }) | Select-Object -First 1; if ($pr) { return [pscustomobject]@{ Name = $pr.Name; Value = $pr.Value } } else { return $null } }
function T([long]$ms) { if ($ms -lt 0) { return '시간 안에 안 됨' } else { return ("{0:N1}초" -f ($ms / 1000.0)) } }
function Open([string]$how = 'key') {
    $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { return $h }
    if ($how -eq 'menu') {
        [void][Drv]::Fg($hwnd)
        if (-not [Drv]::MenuPath($pid0, $hwnd, @('설정|Settings'))) { return [IntPtr]::Zero }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 4000) { $h = [Drv]::FindSettings($pid0, $hwnd); if ($h -ne [IntPtr]::Zero) { [Drv]::Wait(400); return $h }; [Drv]::Wait(100) }
        return [IntPtr]::Zero
    }
    return [Drv]::OpenSettings($pid0, $hwnd, 4000)
}
function Ok([IntPtr]$h) { $sw = [Diagnostics.Stopwatch]::StartNew(); [void][Drv]::InvokeIn($h, 'OkButton'); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::Wait(100) }; [void][Drv]::Fg($hwnd); return $sw }
function Cancel([IntPtr]$h) { [void][Drv]::InvokeIn($h, 'CloseButton'); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::Wait(100) }; if ([Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::CloseWin($h); [Drv]::Wait(500) }; [void][Drv]::Fg($hwnd) }
function SetT([string]$id, [bool]$on) { $h = Open; if ($h -eq [IntPtr]::Zero) { return $null }; $was = [Drv]::GetCheck($h, $id); if (-not [Drv]::SetCheck($h, $id, $on)) { Cancel $h; return $null }; $sw = Ok $h; return [pscustomobject]@{ Was = $was; Sw = $sw } }

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$bak = Join-Path $env:TEMP 'hdr_misc1_settings_backup.json'
$exe = $null; try { $exe = $p.MainModule.FileName } catch { }; if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$pid0 = $p.Id
trap { Tool ("스크립트 오류: {0} (줄 {1})" -f $_.Exception.Message, $_.InvocationInfo.ScriptLineNumber); continue }
$tdir = Join-Path $env:TEMP 'hdrmisc_test'
$desk = @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('CommonDesktopDirectory')) | Where-Object { $_ }

function Rows2 { return @(@([Drv]::VisNames() -split "`n") | Where-Object { $_.Trim() }) }
function Search2([string]$q, [int]$want) {
    [void][Drv]::Fg($hwnd)
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 20000) { [Drv]::Wait(150); $r = @(Rows2 | Where-Object { $_ -match [regex]::Escape($q) }); if ($r.Count -ge $want) { [Drv]::Wait(500); [Drv]::Init($hwnd); [void](CloseHist); return $true } }
    return $false
}
function SearchAny([string]$q) { [void][Drv]::Fg($hwnd); [void][Drv]::SetSearch($q); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 15000 -and -not ([Drv]::FooterText() -match '개\s*결과')) { [Drv]::Wait(150) }; [Drv]::Wait(600); [Drv]::Init($hwnd); [void](CloseHist) }
function NewWin($before, [int]$ms = 5000) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt $ms) { foreach ($x in [Drv]::PopupArr($pid0, $hwnd)) { if ($before -notcontains $x -and [Drv]::Vis($x)) { [Drv]::Wait(600); return $x } }; [Drv]::Wait(80) }; return [IntPtr]::Zero }
function Gone([IntPtr]$h, [int]$ms = 2500) { $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt $ms) { if (-not [Drv]::Vis($h)) { return $true }; [Drv]::Wait(80) }; return $false }
function Shut([IntPtr]$h) { if ([Drv]::Vis($h)) { [void][Drv]::Fg($h); [Drv]::Press(0x1B, $false); if (-not (Gone $h 1500)) { [Drv]::CloseWin($h); [void](Gone $h 1500) } }; [void][Drv]::Fg($hwnd) }
function OpenMenuWin([string]$name) { $before = @([Drv]::PopupArr($pid0, $hwnd)); if (-not [Drv]::MenuPath($pid0, $hwnd, @($name))) { return [IntPtr]::Zero }; return (NewWin $before) }
function DeskLogs { return @($desk | ForEach-Object { Get-ChildItem -LiteralPath $_ -Filter 'HdrTracer_*.txt' -File -ErrorAction SilentlyContinue } | ForEach-Object { $_.FullName }) }
function RTxt($r) { return "($($r[0]),$($r[1])) $($r[2])x$($r[3])" }
function Same($a, $b) { return ([math]::Abs($a[0] - $b[0]) -le 1 -and [math]::Abs($a[1] - $b[1]) -le 1 -and [math]::Abs($a[2] - $b[2]) -le 1 -and [math]::Abs($a[3] - $b[3]) -le 1) }
function Drag([int[]]$from, [int]$dx, [int]$dy) { [Drv]::Down($from[0], $from[1]); [Drv]::Wait(120); for ($s = 1; $s -le 15; $s++) { [Drv]::MoveTo($from[0] + [int]($dx * $s / 15), $from[1] + [int]($dy * $s / 15)); [Drv]::Wait(25) }; [Drv]::Wait(150); [Drv]::Up(); [Drv]::Wait(500) }
function HdrW { return @([Drv]::HdrRects($hwnd) | ForEach-Object { $a = $_ -split '\|'; [pscustomobject]@{ Id = $a[0]; L = [int]$a[1]; R = [int]$a[2]; W = [int]$a[2] - [int]$a[1] } }) }
function Relaunch { if (-not (ExitApp)) { return $false }; if (-not (LaunchWait)) { return $false }; [void](WaitReady2 120); $s = [Diagnostics.Stopwatch]::StartNew(); while ($s.Elapsed.TotalSeconds -lt 60 -and -not ([Drv]::FooterText() -match '총\s*[\d,]+\s*개|개\s*결과')) { [Drv]::Wait(200) }; [Drv]::Wait(800); [Drv]::Init($hwnd); return $true }
function Want2([int[]]$n) { return [bool]($n | Where-Object { Want $_ }) }

">>> 앱을 켜 둔다 (보통 크기 창 · 한국어). 약 3~4분, 마우스 · 키보드를 건드리지 않는다"
">>> 정보 · 단축키 창을 열어 읽는다. 창을 최소 크기까지 줄이고 크기를 바꿔 가며 헤더와 열을 잰다. 시험 파일 3개를 골라 Del 로 다중 삭제 창을 띄운 뒤 Esc 로 닫는다 (삭제 안 함)"
">>> 앱을 메뉴 '종료' 로 끄고 다시 켜기를 몇 번 한다. 열 너비를 초기화한다. 끝나면 앱 종료 → 설정 파일 되돌림 → 다시 실행 (창 · 열 너비 · 정렬이 처음과 같아진다)"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd); [Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::ListEl) { "검색창 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함"; return }
if ([Drv]::IsZoomed($hwnd)) { "창이 최대화돼 있음 → 보통 크기로 바꾼 뒤 다시 실행"; return }
$j0 = J; if (-not $j0) { "설정 파일을 읽지 못함 → 시작하지 않음"; return }
Copy-Item -LiteralPath $cfg -Destination $bak -Force
$r0 = [Drv]::WinRect($hwnd); $q0 = [Drv]::GetSearch(); $logs0 = DeskLogs
$wa = [System.Windows.Forms.Screen]::FromHandle($hwnd).WorkingArea
New-Item -ItemType Directory -Force -Path $tdir | Out-Null
foreach ($n in 'del1', 'del2', 'del3', 'a') { Set-Content -LiteralPath (Join-Path $tdir "hdrmisc_$n.txt") -Value "hdrmisc $n" -Encoding ASCII }
"처음: 창 $(RTxt $r0) · 바탕화면 진단 로그 $($logs0.Count)개 · 설정 백업 '$bak' · 시험 파일 4개 만듦"
$vi = (Get-Item -LiteralPath $exe).VersionInfo
$reg = @(Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*' -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'HdrTracer*' })

if ((Go) -and (Want2 @(1, 2))) {
    ""; "[1 · 2] 메뉴 → 정보 창 · 버전"
    $h = OpenMenuWin '정보'
    if ($h -eq [IntPtr]::Zero) { Tool "정보 창이 뜨지 않음" }
    else {
        $t = [Drv]::DlgText($h) -replace "`r?`n", ' / '
        $v = $(if ($t -match '(\d+\.\d+\.\d+(\.\d+)?)') { $Matches[1] } else { '' })
        $fv = ($vi.ProductVersion -split '[+ ]')[0]; $rv = @($reg | ForEach-Object { $_.DisplayVersion }) -join ','
        Write-Host "    정보 창 글자: $t"
        if (Want 1) { Mark ($t.Length -gt 5) ("정보 창 뜸 · 글자 {0}자" -f $t.Length) }
        if (Want 2) { $three = { param($x) (($x -split '\.')[0..2] -join '.') }; Mark ($v -and $v -ne '1.0' -and (& $three $v) -eq (& $three $fv) -and ($reg.Count -eq 0 -or @($reg | Where-Object { (& $three $_.DisplayVersion) -eq (& $three $v) }).Count -ge 1)) ("정보 창 버전 '{0}' · exe 제품 버전 '{1}' (파일 버전 '{2}') · 설치 정보(레지스트리) 버전 '{3}'" -f $v, $vi.ProductVersion, $vi.FileVersion, $rv) }
        Shut $h
    }
}

if ((Go) -and (Want 3)) {
    ""; "[3] 프로그램 및 기능의 게시자"
    if (-not $reg.Count) { Tool "설치 정보(레지스트리 Uninstall)에서 HdrTracer 를 찾지 못함" }
    else { Mark (@($reg | Where-Object { $_.Publisher -eq 'HaeDream' }).Count -ge 1) ("설치 정보 {0}개: {1}" -f $reg.Count, (@($reg | ForEach-Object { "'$($_.DisplayName)' 게시자 '$($_.Publisher)' 버전 '$($_.DisplayVersion)'" }) -join ' / ')) }
}

if ((Go) -and (Want 4)) {
    ""; "[4] 실행 파일 속성의 파일 설명"
    Mark ($vi.FileDescription -eq 'HdrTracer') ("파일 설명 '{0}' · 제품 이름 '{1}' · 파일 버전 '{2}'" -f $vi.FileDescription, $vi.ProductName, $vi.FileVersion)
}

if ((Go) -and (Want 5)) {
    ""; "[5] 메뉴 → 단축키 창"
    $h = OpenMenuWin '단축키'
    if ($h -eq [IntPtr]::Zero) { Tool "단축키 창이 뜨지 않음" }
    else {
        $t = [Drv]::DlgText($h) -replace "`r?`n", ' / '
        Mark (($t -match 'Ctrl|F\d|Enter|Esc') -and $t.Length -gt 20) ("단축키 창 글자 {0}자: {1}" -f $t.Length, $(if ($t.Length -gt 200) { $t.Substring(0, 200) + ' …' } else { $t }))
        Shut $h
    }
}

if ((Go) -and (Want 9)) {
    ""; "[9] 최소 크기 이하로 안 줄어든다"
    [Drv]::MoveWin($hwnd, ($wa.Left + 100), ($wa.Top + 100), 200, 150); [Drv]::Wait(600); $a = [Drv]::WinRect($hwnd)
    [Drv]::MoveWin($hwnd, ($wa.Left + 100), ($wa.Top + 100), $r0[2], $r0[3]); [Drv]::Wait(600)
    $w = [Drv]::WinRect($hwnd); Drag @(($w[0] + $w[2] - 3), ($w[1] + $w[3] - 3)) (-($w[2] - 120)) (-($w[3] - 100)); $b = [Drv]::WinRect($hwnd)
    [Drv]::Init($hwnd); $s = [Drv]::RectIn($hwnd, 'SearchBox'); $f = [Drv]::RectIn($hwnd, 'FooterText')
    Mark ($a[2] -gt 200 -and $a[3] -gt 150 -and [math]::Abs($a[2] - $b[2]) -le 1 -and [math]::Abs($a[3] - $b[3]) -le 1) ("200x150 으로 줄이려 함 → {0}x{1} · 모서리를 끝까지 끌어 줄임 → {2}x{3} (최소 크기에서 멈춤 · 검색창 {4} · 하단 {5})" -f $a[2], $a[3], $b[2], $b[3], $(if ($s) { "보임" } else { '안 보임' }), $(if ($f) { '보임' } else { '안 보임' }))
    [Drv]::MoveWin($hwnd, $r0[0], $r0[1], $r0[2], $r0[3]); [Drv]::Wait(500); [Drv]::Init($hwnd)
}

if ((Go) -and (Want 10)) {
    ""; "[10] 창 크기를 바꿔도 헤더와 데이터 열이 맞는다 (스크롤바 있을 때 · 없을 때)"
    $states = @(); $bad = 0; $script:outs = @(); $script:shots = @()
    foreach ($q in 'hdrmisc_', 'dll') {
        if ($q -eq 'hdrmisc_') { if (-not (Search2 'hdrmisc_' 4)) { Tool "시험 파일이 검색되지 않음"; break } } else { SearchAny $q }
        foreach ($wd in @($r0[2], ($r0[2] + 300), ($r0[2] - 200))) {
            [Drv]::MoveWin($hwnd, ($wa.Left + 100), ($wa.Top + 100), $wd, $r0[3]); [Drv]::Wait(700); [Drv]::Init($hwnd)
            $hs = HdrW; $cs = @([Drv]::RowCells(0) | ForEach-Object { $a = $_ -split '\|', 4; [pscustomobject]@{ T = $a[0]; L = [int]$a[1]; R = [int]$a[2]; N = $a[3] } })
            $offs = @(); $out = 0; $offN = @{}
            foreach ($hh in $hs) {
                $c = @($cs | Where-Object { $_.L -ge $hh.L - 2 -and $_.L -lt $hh.R } | Select-Object -First 1)
                if (-not $c.Count) { $offs += "$($hh.Id.Substring(3))=없음"; $out++; continue }
                if ($c[0].R -gt $hh.R + 2) { $out++; $script:outs += ("'{0}' 너비 {1}: {2} 열 칸 '{3}' 오른쪽 끝 {4} > 헤더 오른쪽 끝 {5}" -f $q, $wd, $hh.Id.Substring(3), $c[0].N, $c[0].R, $hh.R) }
                $offs += "$($hh.Id.Substring(3))=$($c[0].L - $hh.L)"; $offN[$hh.Id] = $c[0].L - $hh.L
            }
            $sb = [Drv]::VScroll()
            $states += [pscustomobject]@{ Q = $q; W = $wd; Sb = $sb; Offs = ($offs -join ' '); Out = $out; N = $offN }
            if ($out) { $lt = [int][Drv]::ListTop; $png = Join-Path $PSScriptRoot ("columns_{0}_{1}.png" -f $q, $wd); $wr = [Drv]::WinRect($hwnd); [void][Drv]::SaveShot($wr[0], ($lt - 40), $wr[2], 150, $png, 0); $script:shots += $png }
            Write-Host ("    '{0}' 창 너비 {1} · 세로 스크롤바 {2} · 헤더 왼쪽 끝에서 첫 줄 칸 왼쪽까지: {3} · 헤더 밖으로 나간 칸 {4}" -f $q, $wd, $sb, ($offs -join ' '), $out)
            if ($out) { $bad++ }
        }
    }
    $spread = @(foreach ($id in 'HdrDrive', 'HdrName', 'HdrPath', 'HdrSize', 'HdrDate') { $v = @($states | ForEach-Object { $_.N[$id] } | Where-Object { $null -ne $_ }); if ($v.Count) { [pscustomobject]@{ Id = $id.Substring(3); Min = ($v | Measure-Object -Minimum).Minimum; Max = ($v | Measure-Object -Maximum).Maximum } } })
    $sbs = @($states | ForEach-Object { $_.Sb } | Sort-Object -Unique)
    $script:outs | ForEach-Object { Write-Host "    헤더 밖: $_" }
    if ($script:shots.Count) { Write-Host ("    그 상태 화면 저장: {0}" -f ($script:shots -join ', ')) }
    Mark ($states.Count -eq 6 -and $sbs.Count -eq 2 -and @($spread | Where-Object { $_.Max - $_.Min -gt 1 }).Count -eq 0 -and $bad -eq 0) ("열마다 6가지 상태의 칸 위치 차이 (1px 이하면 반올림 차이): {0} · 스크롤바 있음/없음 둘 다 잼 {1} · 헤더 밖 칸 있는 상태 {2}" -f (@($spread | ForEach-Object { "$($_.Id) $($_.Min)~$($_.Max)" }) -join ', '), ($sbs.Count -eq 2), $bad)
    [Drv]::MoveWin($hwnd, $r0[0], $r0[1], $r0[2], $r0[3]); [Drv]::Wait(500); [Drv]::Init($hwnd)
}

if ((Go) -and (Want 11)) {
    ""; "[11] 다중 삭제 다이얼로그 (3개 선택 → Del → Esc)"
    if (-not (Search2 'hdrmisc_del' 3)) { Tool "삭제용 시험 파일 3개가 검색되지 않음" }
    else {
        [Drv]::ClickSlot(0, $false); [Drv]::Wait(200); [Drv]::ClickSlot(1, $true); [Drv]::Wait(200); [Drv]::ClickSlot(2, $true); [Drv]::Wait(400)
        $nSel = @([Drv]::ListSel()).Count
        $before = @([Drv]::PopupArr($pid0, $hwnd)); [void][Drv]::Fg($hwnd); [Drv]::Press(0x2E, $false); $h = NewWin $before
        if ($h -eq [IntPtr]::Zero) { Tool "다중 삭제 창이 뜨지 않음 (선택 $nSel 개)" }
        else {
            [Drv]::ParkCorner(); [Drv]::Wait(300)
            $wr = [Drv]::WinRectOf($h); $mon = [System.Windows.Forms.Screen]::FromHandle($h).WorkingArea
            $els = @([Drv]::DlgTextRects($h) | ForEach-Object { $a = $_ -split '\|', 6; [pscustomobject]@{ T = $a[0]; L = [int]$a[1]; Tp = [int]$a[2]; R = [int]$a[3]; B = [int]$a[4]; N = $a[5] } })
            $outside = @($els | Where-Object { $_.L -lt $wr[0] -or $_.Tp -lt $wr[1] -or $_.R -gt $wr[2] -or $_.B -gt $wr[3] })
            $txt = @($els | Where-Object { $_.T -eq 'Text' -and $_.N })
            $ov = 0; for ($i = 0; $i -lt $txt.Count; $i++) { for ($k = $i + 1; $k -lt $txt.Count; $k++) { $x = $txt[$i]; $y = $txt[$k]; if ($x.L -lt $y.R - 1 -and $y.L -lt $x.R - 1 -and $x.Tp -lt $y.B - 1 -and $y.Tp -lt $x.B - 1) { $ov++ } } }
            $names = @(1..3 | Where-Object { [Drv]::DlgText($h) -match "hdrmisc_del$_" })
            $inScreen = $wr[0] -ge $mon.Left -and $wr[1] -ge $mon.Top -and $wr[2] -le $mon.Right -and $wr[3] -le $mon.Bottom
            $png = Join-Path $PSScriptRoot 'multi_delete_dialog.png'; [void][Drv]::SaveShot($wr[0], $wr[1], ($wr[2] - $wr[0]), ($wr[3] - $wr[1]), $png, 0)
            Write-Host ("    창 글자: {0}" -f ([Drv]::DlgText($h) -replace "`r?`n", ' / '))
            Shut $h
            $left = @(1..3 | Where-Object { Test-Path -LiteralPath (Join-Path $tdir "hdrmisc_del$_.txt") }).Count
            Mark ($nSel -eq 3 -and $outside.Count -eq 0 -and $ov -eq 0 -and $inScreen -and $left -eq 3) ("선택 {0}개 · 창 ({1}) 화면 안 {2} · 창 밖으로 나간 글자 · 버튼 {3}개 · 서로 겹친 글자 {4}쌍 · 창에 보인 시험 파일 이름 {5}개 · Esc 뒤 파일 남음 {6}개 · 화면 저장 {7}" -f $nSel, ($wr -join ','), $inScreen, $outside.Count, $ov, $names.Count, $left, $png)
        }
    }
}

if ((Go) -and (Want2 @(6, 8))) {
    ""; "[6 · 8] 메뉴 '종료' → 완전 종료 · 다시 실행하면 창 크기 · 위치 · 최대화 복원"
    [void][Drv]::SetText(''); $tr = @(($wa.Left + 150), ($wa.Top + 120), 1000, 650)
    [Drv]::MoveWin($hwnd, $tr[0], $tr[1], $tr[2], $tr[3]); [Drv]::Wait(600); $a = [Drv]::WinRect($hwnd); $oldPid = $pid0
    $ex = ExitApp; [Drv]::Wait(1500)
    $alive = @(Get-Process -Name HdrTracer -ErrorAction SilentlyContinue).Count
    if (Want 6) { Mark ($ex -and $alive -eq 0) ("메뉴 '종료' → 프로세스 남음 {0}개 (이전 PID {1})" -f $alive, $oldPid) }
    if (-not (LaunchWait)) { Tool "다시 실행하지 못함" }
    else {
        [void](WaitReady2 120); [Drv]::Wait(800); [Drv]::Init($hwnd); $b = [Drv]::WinRect($hwnd); $z1 = [Drv]::IsZoomed($hwnd)
        $mx = $false; $c = [Drv]::RectIn($hwnd, 'MaximizeButton'); if ($c) { [Drv]::LeftAt([int](($c[0] + $c[2]) / 2), [int](($c[1] + $c[3]) / 2)); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and -not [Drv]::IsZoomed($hwnd)) { [Drv]::Wait(50) }; $mx = [Drv]::IsZoomed($hwnd) }
        $ok2 = Relaunch; $z2 = [Drv]::IsZoomed($hwnd)
        $c = [Drv]::RectIn($hwnd, 'MaximizeButton'); if ($c) { [Drv]::LeftAt([int](($c[0] + $c[2]) / 2), [int](($c[1] + $c[3]) / 2)); $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::IsZoomed($hwnd)) { [Drv]::Wait(50) }; [Drv]::Wait(500) }
        $d = [Drv]::WinRect($hwnd)
        if (Want 8) { Mark ((Same $a $b) -and -not $z1 -and $mx -and $ok2 -and $z2 -and (Same $a $d)) ("보통 {0} 로 종료 → 다시 실행 {1} (최대화 {2}) / 최대화로 종료 → 다시 실행 최대화 {3} → 복원 {4}" -f (RTxt $a), (RTxt $b), $z1, $z2, (RTxt $d)) }
    }
}

if ((Go) -and (Want 12)) {
    ""; "[12] 초기화 상태(열 너비 설정 없음)로 시작하면 헤더 너비가 초기값"
    if (-not [Drv]::MenuPath($pid0, $hwnd, @('컬럼 너비 초기화'))) { Tool "메뉴 '컬럼 너비 초기화' 를 누르지 못함" }
    else {
        [Drv]::Wait(800); [Drv]::Init($hwnd); $w1 = HdrW
        if (-not (ExitApp)) { Tool "앱을 끄지 못함" }
        else {
            $js = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json
            $cw = @($js.PSObject.Properties | Where-Object { $_.Name -like 'ColWidth*' } | ForEach-Object { "$($_.Name)=$($_.Value)" })
            foreach ($pp in @($js.PSObject.Properties | Where-Object { $_.Name -like 'ColWidth*' })) { $js.PSObject.Properties.Remove($pp.Name) }
            [IO.File]::WriteAllText($cfg, ($js | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
            if (-not (LaunchWait)) { Tool "다시 실행하지 못함" }
            else {
                [void](WaitReady2 120); [Drv]::Wait(800); [Drv]::Init($hwnd); $w2 = HdrW
                $diff = @(for ($i = 0; $i -lt $w1.Count; $i++) { if ($i -lt $w2.Count -and [math]::Abs($w1[$i].W - $w2[$i].W) -gt 1) { $w1[$i].Id } })
                Mark ($w1.Count -eq 5 -and $w2.Count -eq 5 -and $diff.Count -eq 0) ("'컬럼 너비 초기화' 뒤 너비 {0} / 열 너비 설정({1}) 을 지우고 시작 → {2} · 다른 열 {3}" -f (@($w1 | ForEach-Object { "$($_.Id.Substring(3))=$($_.W)" }) -join ' '), ($cw -join ', '), (@($w2 | ForEach-Object { "$($_.Id.Substring(3))=$($_.W)" }) -join ' '), $(if ($diff.Count) { $diff -join ', ' } else { '없음' }))
            }
        }
    }
}

""
"[정리] 앱 종료 → 설정 파일 되돌림 → 다시 실행 → 시험 파일 지움"
foreach ($x in [Drv]::PopupArr($pid0, $hwnd)) { if ([Drv]::Vis($x)) { Shut $x } }
[void][Drv]::Fg($hwnd); [void](CloseHist); [void][Drv]::SetText('')
$restored = $false
if (ExitApp) { Copy-Item -LiteralPath $bak -Destination $cfg -Force; $restored = $true; $null = LaunchWait; [void](WaitReady2 120) }
else { "  앱을 종료하지 못해 설정 파일을 되돌리지 못함 → 앱을 끈 뒤 '$bak' 를 '$cfg' 로 복사하세요" }
if ($q0) { [void][Drv]::SetSearch($q0); [Drv]::Wait(800) }
Remove-Item -LiteralPath $tdir -Recurse -Force -ErrorAction SilentlyContinue
$j9 = J
$same9 = $j9 -and (($j9 | ConvertTo-Json -Depth 10 -Compress) -eq ((Get-Content -LiteralPath $bak -Raw -Encoding UTF8 | ConvertFrom-Json) | ConvertTo-Json -Depth 10 -Compress))
Mark ($restored -and $same9 -and -not (Test-Path -LiteralPath $tdir)) ("설정 파일 되돌림 {0} · 처음과 같음 {1} · 창 {2} · 시험 파일 남음 {3}" -f $restored, $same9, (RTxt ([Drv]::WinRect($hwnd))), (Test-Path -LiteralPath $tdir))
if ($restored -and $same9) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }

if ((Go) -and (Want 7)) {
    ""; "[7] 바탕화면에 진단 로그 파일(HdrTracer_*.txt)이 생기지 않는다 (위에서 앱을 여러 번 켜고 끈 뒤)"
    $logs9 = DeskLogs; $new = @($logs9 | Where-Object { $logs0 -notcontains $_ })
    Mark ($logs9.Count -eq 0) ("바탕화면 ({0}) 의 HdrTracer_*.txt: 처음 {1}개 · 지금 {2}개 · 새로 생긴 것 {3}개 {4}" -f ($desk -join ', '), $logs0.Count, $logs9.Count, $new.Count, ($logs9 -join ', '))
}
""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { if ($Only) { "판정: 정상 - [$Only] 항목이 기대대로 동작한다" } else { "판정: 정상 - 13장 [1]~[12] 항목이 모두 기대대로 동작한다" } }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
