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
$script:tool2 = 0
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
function Lay([IntPtr]$h) { return @([Drv]::Layout($h) | ForEach-Object { $a = $_ -split '\|', 7; [pscustomobject]@{ Id = $a[0]; Type = $a[1]; L = [int]$a[2]; T = [int]$a[3]; R = [int]$a[4]; B = [int]$a[5]; Name = $a[6] } }) }
function Overlaps($items) {
    $res = @()
    for ($i = 0; $i -lt $items.Count; $i++) { for ($k = $i + 1; $k -lt $items.Count; $k++) {
        $a = $items[$i]; $b = $items[$k]
        if ($a.L -lt $b.R - 1 -and $b.L -lt $a.R - 1 -and $a.T -lt $b.B - 1 -and $b.T -lt $a.B - 1) { $res += "$($a.Id)×$($b.Id)" }
    } }
    return $res
}
function Tabs([IntPtr]$h, [int]$n) { $seq = @(); [void][Drv]::Fg($h); for ($i = 0; $i -lt $n; $i++) { [Drv]::Press(0x09, $false); [Drv]::Wait(250); $f = [Drv]::FocusInfo() -split '\|'; $seq += $(if ($f[1]) { $f[1] } else { "($($f[2]))" }) }; return $seq }
function TabTo([IntPtr]$h, [string]$id) { [void][Drv]::Fg($h); for ($i = 0; $i -lt 14; $i++) { [Drv]::Press(0x09, $false); [Drv]::Wait(220); if (([Drv]::FocusInfo() -split '\|')[1] -eq $id) { return $true } }; return $false }
function RingOf([IntPtr]$h, [string]$id, [string]$other) {
    $r = [Drv]::RectIn($h, $id); if (-not $r) { return $null }
    $pad = [int](8 * [Drv]::Scale); $x = $r[0] - $pad; $y = $r[1] - $pad; $w = $r[2] - $r[0] + 2 * $pad; $ht = $r[3] - $r[1] + 2 * $pad
    $wr = [Drv]::WinRectOf($h); if ($wr) { if ($x -lt $wr[0]) { $w -= ($wr[0] - $x); $x = $wr[0] }; if ($y -lt $wr[1]) { $ht -= ($wr[1] - $y); $y = $wr[1] }; if ($x + $w -gt $wr[2]) { $w = $wr[2] - $x }; if ($y + $ht -gt $wr[3]) { $ht = $wr[3] - $y } }
    [Drv]::ParkCorner()
    if (-not (TabTo $h $other)) { return $null }
    [Drv]::Wait(300); $a = [Drv]::Snap($x, $y, $w, $ht)
    if (-not (TabTo $h $id)) { return $null }
    [Drv]::Wait(300); $b = [Drv]::Snap($x, $y, $w, $ht)
    $q = [Drv]::Ring($a, $b, $w, $ht) -split '\|'
    $sides = @([double]$q[0], [double]$q[1], [double]$q[2], [double]$q[3])
    return [pscustomobject]@{ Top = $sides[0]; Bottom = $sides[1]; Left = $sides[2]; Right = $sides[3]; W = [int]$q[6]; H = [int]$q[7]; Gray = [double]$q[8]; Full = (@($sides | Where-Object { $_ -ge 0.25 }).Count -eq 4); Txt = ("위 {0:P0} · 아래 {1:P0} · 왼쪽 {2:P0} · 오른쪽 {3:P0} · 크기 {4}x{5} (컨트롤 {6}x{7}) · 회색 {8:P0}" -f $sides[0], $sides[1], $sides[2], $sides[3], $q[6], $q[7], ($r[2] - $r[0]), ($r[3] - $r[1]), [double]$q[8]) }
}
function WaitCount([int]$not, [int]$ms, $sw) { while ($sw.ElapsedMilliseconds -lt $ms) { $c = Cnt; if ($c -ge 0 -and $c -ne $not) { return $sw.ElapsedMilliseconds }; [Drv]::Wait(50) }; return -1 }
function Relaunch { $x = LaunchWait; if (-not $x) { return $null }; $w = WaitReady2 120; [Drv]::Wait(1000); [void][Drv]::Fg($hwnd); return $w }

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$bak = Join-Path $env:TEMP 'hdr_settings_backup.json'
$exe = $null
try { $exe = $p.MainModule.FileName } catch { }
if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$pid0 = $p.Id
$order = @('RemovableCheckBox', 'TrayCheckBox', 'HiddenSystemCheckBox', 'AutoStartCheckBox', 'HotkeyCheckBox', 'RestoreSearchCheckBox')
$titles = @('UsbTitle', 'TrayTitle', 'HiddenTitle', 'AutoStartTitle', 'HotkeyTitle', 'RestoreSearchTitle')

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다$(if ($Only) { " · 이번에는 [$Only] 가 든 묶음만 확인한다" })"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 5~6분). 설정 창을 스크립트가 열고 닫고, 언어를 영어로 바꿨다 되돌리고, 앱을 여러 번 종료 · 재실행한다"
">>> 시작할 때 설정 파일을 '$bak' 에 복사해 두고, 끝나면 앱을 종료한 뒤 그대로 되돌려 놓고 다시 실행한다 (검색 기록 · 정렬 · 모든 설정이 처음과 같아진다)"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if (@(StrayDlgs).Count -gt 0 -or [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { "앱에 대화 상자 · 설정 창이 떠 있음 → 닫고 다시 실행"; return }
$j0 = J
if (-not $j0) { "설정 파일($cfg)을 읽지 못함 → 시작하지 않음"; return }
Copy-Item -LiteralPath $cfg -Destination $bak -Force
$h0 = @($j0.SearchHistory | Where-Object { $_ })
"처음: 검색 기록 $($h0.Count)개 / 정렬 $($j0.SortColumn)/$($j0.SortAscending) / 설정 파일 백업 $((Get-Item $bak).Length) B"
"    설정 키: " + (($j0.PSObject.Properties | Where-Object { $_.Name -match 'Removable|Tray|Hidden|AutoStart|Hotkey|Restore|Exclu|Lang' } | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' · ')

if ((Go) -and (@(1, 2, 3, 4, 24) | Where-Object { Want $_ }).Count) {
    ""
    "[1] 설정 창이 열린다 (Ctrl+, / 메뉴 양쪽 다)"
    $hk = Open 'key'; $okK = $hk -ne [IntPtr]::Zero; if ($okK) { Cancel $hk }
    $hm = Open 'menu'; $okM = $hm -ne [IntPtr]::Zero
    if (Want 1) { Mark ($okK -and $okM) ("Ctrl+, 로 열림 {0} · 메뉴 → 설정 으로 열림 {1}" -f $okK, $okM) }
    if ($okM) {
        $L = Lay $hm
        $wr = [Drv]::WinRectOf($hm)
        $byId = @{}; foreach ($e in $L) { if ($e.Id -and -not $byId.ContainsKey($e.Id)) { $byId[$e.Id] = $e } }
        if (Want 2) { $sec = @($L | Where-Object { $_.Type -eq 'Text' -and $_.Name -match '^(인덱싱|Indexing)$' }); Mark ($sec.Count -eq 0) ("'인덱싱' 구역 제목 글자 {0}개 (기대: 0)" -f $sec.Count) }
        if (Want 3) {
            $u = $byId['UsbTitle']; $tb = $byId['TitleText']
            $gap = $(if ($u -and $wr) { $u.T - ($wr[1] + [int](32 * [Drv]::Scale)) } else { -999 })
            $lim = 26 * [Drv]::Scale
            Mark ($gap -ge 0 -and $gap -le $lim) ("제목 줄 아래 → 첫 항목 '{0}' 까지 {1} px (배율 {2}, 기대: {3:N0} px 이하 · 설계 16)" -f $u.Name, $gap, [Drv]::Scale, $lim)
        }
        $tog = @($order | ForEach-Object { $byId[$_] }); $tit = @($titles | ForEach-Object { $byId[$_] })
        if ((Want 4) -or (Want 24)) {
            $missing = @($order + $titles + @('ExcludedTitle', 'ExcludedBox', 'OkButton', 'CloseButton') | Where-Object { -not $byId.ContainsKey($_) })
            $ys = @($titles + @('ExcludedTitle', 'ExcludedBox') | ForEach-Object { $byId[$_].T })
            $sorted = ((@($ys | Sort-Object) -join ',') -eq ($ys -join ','))
            $rightX = @($tog | ForEach-Object { $_.R } | Sort-Object -Unique)
            $sameRow = @(for ($i = 0; $i -lt 6; $i++) { $t1 = $tit[$i]; $g = $tog[$i]; ($g.L -gt $t1.L) -and ($g.T -lt $t1.B + 30 * [Drv]::Scale) -and ($g.B -gt $t1.T - 10) }) | Where-Object { -not $_ }
            $ov = Overlaps @($L | Where-Object { $_.Id -and $_.Id -ne 'StatusText' -and $_.Type -ne 'Button' -or $_.Id -eq 'OkButton' })
            $inWin = @($L | Where-Object { $_.L -lt $wr[0] -or $_.R -gt $wr[2] -or $_.B -gt $wr[3] }).Count
            if (Want 4) { Mark ($missing.Count -eq 0 -and $sorted -and $ov.Count -eq 0 -and $inWin -eq 0) ("항목 빠짐 {0}{1} · 위→아래 순서(이동식 · 트레이 · 숨김 · 자동 실행 · 단축키 · 검색어 복원 · 제외 폴더) 맞음 {2} · 겹침 {3}{4} · 창 밖으로 나감 {5}" -f $missing.Count, $(if ($missing.Count) { " ($($missing -join ', '))" } else { '' }), $sorted, $ov.Count, $(if ($ov.Count) { " ($($ov -join ', '))" } else { '' }), $inWin) }
            if (Want 24) { Mark ($tog.Count -eq 6 -and @($tog | Where-Object { -not $_ }).Count -eq 0 -and $rightX.Count -le 2 -and @($sameRow).Count -eq 0 -and $ov.Count -eq 0) ("토글 6개: 오른쪽 끝 x {0} · 각 토글이 자기 제목 오른쪽 같은 줄 {1}/6 · 겹침 {2}" -f ($rightX -join ','), (6 - @($sameRow).Count), $ov.Count) }
        }
        Cancel $hm
    }
}

if ((Go) -and (Want 5)) {
    ""
    "[5] 언어를 바꿔도 설정 창이 정상이다 (영어로 바꿔 보고 되돌림)"
    $lang0 = JKey 'Lang'
    if (-not [Drv]::MenuPath($pid0, $hwnd, @('언어|Language', '영어|English'))) { $script:tool2++; Write-Host "  [스크립트 문제] 메뉴에서 언어 → 영어 를 누르지 못함 (나머지 항목은 계속 확인)"; Write-Host "    $([Drv]::LastMenu)"; Back }
    else {
        [Drv]::Wait(1200)
        $h = Open 'key'
        if ($h -eq [IntPtr]::Zero) { Tool "영어로 바꾼 뒤 설정 창이 열리지 않음" }
        else {
            $L = Lay $h; $wr = [Drv]::WinRectOf($h)
            $byId = @{}; foreach ($e in $L) { if ($e.Id -and -not $byId.ContainsKey($e.Id)) { $byId[$e.Id] = $e } }
            $tt = @($titles | ForEach-Object { $byId[$_].Name })
            $hangul = @($L | Where-Object { $_.Name -match '[가-힣]' -and $_.Id -ne 'StatusText' }).Count
            $ov = Overlaps @($L | Where-Object { $_.Id -and $_.Id -ne 'StatusText' -and $_.Type -ne 'Button' -or $_.Id -eq 'OkButton' })
            $inWin = @($L | Where-Object { $_.L -lt $wr[0] -or $_.R -gt $wr[2] -or $_.B -gt $wr[3] }).Count
            Cancel $h
            $back = [Drv]::MenuPath($pid0, $hwnd, @('Language|언어', 'Korean|한국어'))
            if (-not $back) { Tool "한국어로 되돌리지 못함 → 정리 단계에서 설정 파일로 되돌림 · $([Drv]::LastMenu)" }
            [Drv]::Wait(1200)
            $lang1 = JKey 'Lang'
            Mark ($hangul -eq 0 -and $ov.Count -eq 0 -and $inWin -eq 0 -and $back) ("영어 설정 창: 제목 '{0}' · 한글이 남은 글자 {1} · 겹침 {2}{3} · 창 밖 {4} → 한국어로 되돌림 {5} (설정 {6} → {7})" -f ($tt -join "' / '"), $hangul, $ov.Count, $(if ($ov.Count) { " ($($ov -join ', '))" } else { '' }), $inWin, $back, $lang0.Value, $lang1.Value)
        }
    }
}

if ((Go) -and (@(11, 12, 13, 25) | Where-Object { Want $_ }).Count) {
    ""
    "[12] Tab 포커스가 화면에 보이는 순서대로 이동한다 / [11][25] 포커스 사각형 / [13] Space · Enter"
    $h = Open 'key'
    if ($h -eq [IntPtr]::Zero) { Tool "설정 창이 열리지 않음" }
    else {
        $seq = @(Tabs $h 18)
        $cycle = @('RemovableCheckBox', 'TrayCheckBox', 'HiddenSystemCheckBox', 'AutoStartCheckBox', 'HotkeyCheckBox', 'RestoreSearchCheckBox', 'ExcludedBox', 'OkButton', 'CloseButton')
        $start = [array]::IndexOf($seq, 'RemovableCheckBox')
        $okSeq = $start -ge 0 -and $start + 8 -lt $seq.Count -and ((@($seq[$start..($start + 8)]) -join ',') -eq ($cycle -join ','))
        if (Want 12) { Mark $okSeq ("Tab 18번: {0} (기대: 이동식 → 트레이 → 숨김 → 자동 실행 → 단축키 → 검색어 복원 → 제외 폴더 → 확인 → 닫기 순으로 돎)" -f ($seq -join ' → ')) }
        if (Want 11) { $rg = RingOf $h 'TrayCheckBox' 'HiddenSystemCheckBox'; if (-not $rg) { Tool "트레이 토글로 Tab 이동을 하지 못함" } else { Mark ($rg.Full -and $rg.Gray -ge 0.5) ("트레이 토글에 Tab 포커스 → 바뀐 화소로 본 사각형: {0} (기대: 네 변 모두 · 회색)" -f $rg.Txt) } }
        if (Want 25) { $rg = RingOf $h 'CloseButton' 'OkButton'; if (-not $rg) { Tool "닫기 버튼으로 Tab 이동을 하지 못함" } else { Mark ($rg.Full) ("닫기(X) 버튼에 Tab 포커스 → {0} (기대: 네 변 모두 있음 = 잘리지 않음)" -f $rg.Txt) } }
        if (Want 13) {
            $mt0 = (Get-Item -LiteralPath $cfg).LastWriteTime
            $tray0 = [Drv]::GetCheck($h, 'TrayCheckBox')
            if (-not (TabTo $h 'TrayCheckBox')) { Tool "트레이 토글로 Tab 이동을 하지 못함" }
            else {
                [Drv]::Press(0x20, $false); [Drv]::Wait(300); $t1 = [Drv]::GetCheck($h, 'TrayCheckBox')
                [Drv]::Press(0x20, $false); [Drv]::Wait(300); $t2 = [Drv]::GetCheck($h, 'TrayCheckBox')
                [Drv]::Press(0x0D, $false)
                $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { [Drv]::Wait(100) }
                $closed = [Drv]::FindSettings($pid0, $hwnd) -eq [IntPtr]::Zero
                [Drv]::Wait(500)
                $mt1 = (Get-Item -LiteralPath $cfg).LastWriteTime
                Mark ($t1 -eq 1 - $tray0 -and $t2 -eq $tray0 -and $closed) ("트레이 토글에서 Space → {0} → Space → {1} (처음 {2}) · Enter → 창 닫힘 {3} · 설정 파일 저장 시각 바뀜 {4}" -f $t1, $t2, $tray0, $closed, ($mt1 -ne $mt0))
                $h = [IntPtr]::Zero
            }
        }
        if ($h -ne [IntPtr]::Zero -and [Drv]::FindSettings($pid0, $hwnd) -ne [IntPtr]::Zero) { Cancel $h }
    }
}

if ((Go) -and (@(6, 18) | Where-Object { Want $_ }).Count) {
    ""
    "[6] 이동식 드라이브 인덱싱 토글 / [18] 안내 문구가 겹치지 않고 제외 폴더 아래 자기 자리에"
    $h = Open 'key'
    if ($h -eq [IntPtr]::Zero) { Tool "설정 창이 열리지 않음" }
    else {
        $mt0 = (Get-Item -LiteralPath $cfg).LastWriteTime
        $st0 = [Drv]::TextOfId($h, 'StatusText')
        $seenSt = @(); $firstLay = $null; $firstSt = ''; $allOk = $true
        foreach ($id in @('RemovableCheckBox', 'RestoreSearchCheckBox')) {
            $c0 = [Drv]::GetCheck($h, $id); $r = [Drv]::RectIn($h, $id)
            if ($c0 -lt 0 -or -not $r) { $seenSt += "$id=(읽지 못함)"; $allOk = $false; continue }
            $cx = [int](($r[0] + $r[2]) / 2); $cy = [int](($r[1] + $r[3]) / 2)
            $pre = [Drv]::TextOfId($h, 'StatusText')
            [void][Drv]::Fg($h); [Drv]::LeftAt($cx, $cy)
            $sw = [Diagnostics.Stopwatch]::StartNew(); $t = ''
            while ($sw.ElapsedMilliseconds -lt 2000) { $t = [Drv]::TextOfId($h, 'StatusText'); if ($t -and $t -ne $pre) { break }; [Drv]::Wait(100) }
            if ($t -eq $pre) { $t = '' }
            $c1 = [Drv]::GetCheck($h, $id)
            if ($t -and -not $firstLay) { $firstLay = Lay $h; $firstSt = $t }
            if (-not $t -or $c1 -ne 1 - $c0) { $allOk = $false }
            $seenSt += ("{0} 마우스 클릭 {1}→{2}: '{3}'" -f ($id -replace 'CheckBox$', ''), $c0, $c1, $t)
            [Drv]::LeftAt($cx, $cy); [Drv]::Wait(400)
            $seenSt += ("{0} 다시 클릭 → {1}: '{2}'" -f ($id -replace 'CheckBox$', ''), [Drv]::GetCheck($h, $id), [Drv]::TextOfId($h, 'StatusText'))
        }
        [Drv]::ParkCorner()
        $L = $(if ($firstLay) { $firstLay } else { Lay $h })
        $byId = @{}; foreach ($e in $L) { if ($e.Id -and -not $byId.ContainsKey($e.Id)) { $byId[$e.Id] = $e } }
        $s = $byId['StatusText']; $ex = $byId['ExcludedBox']
        $ov = @(Overlaps @($L | Where-Object { $_.Id -and $_.Type -ne 'Button' -or $_.Id -eq 'OkButton' }) | Where-Object { $_ -match 'StatusText' })
        if (Want 18) {
            Write-Host ("    처음 안내 '{0}' · 안내를 넣는 코드가 있는 토글 2개를 마우스로 클릭 (저장 안 함, 다시 클릭해 되돌린 뒤 [취소]):" -f $st0)
            $seenSt | ForEach-Object { Write-Host "      $_" }
            Mark ($allOk -and $firstSt -and $s -and $ex -and $s.T -ge $ex.B -and $ov.Count -eq 0) ("안내가 나온 때 '{0}' · 위치 y {1}~{2} (제외 폴더 입력창 아래 끝 {3}) · 겹침 {4}{5} (기대: 두 토글 모두 클릭 직후 안내 글자 · 입력창 아래 · 0)" -f $firstSt, $s.T, $s.B, $ex.B, $ov.Count, $(if ($ov.Count) { " ($($ov -join ', '))" } else { '' }))
        }
        Cancel $h
        $mt1 = (Get-Item -LiteralPath $cfg).LastWriteTime
        if ($mt1 -ne $mt0) { Write-Host "    주의: [취소] 했는데 설정 파일 저장 시각이 바뀜" }
        $h = Open 'key'
        $r0 = [Drv]::GetCheck($h, 'RemovableCheckBox')
        [void][Drv]::SetCheck($h, 'RemovableCheckBox', ($r0 -ne 1))
        $sw = Ok $h
        $k1 = JKey 'Removable'
        $s2 = SetT 'RemovableCheckBox' ($r0 -eq 1)
        $k2 = JKey 'Removable'
        if (Want 6) { Mark ($s2 -and "$($k1.Value)" -ne "$($k2.Value)" -and (($k2.Value -eq $true) -eq ($r0 -eq 1))) ("처음 {0} → 바꿔 저장 '{1}={2}' → 되돌려 저장 '{1}={3}' (기대: 바뀌었다가 처음 값)" -f $r0, $k1.Name, $k1.Value, $k2.Value) }
    }
}

if ((Go) -and (@(8, 9) | Where-Object { Want $_ }).Count) {
    ""
    "[8] 숨김·시스템 항목 표시: 켜면 *.jpg 결과에 숨김+시스템 항목이 늘고, 끄면 사라진다 / [9] 확인 → 결과가 즉시 갱신된다"
    if (-not (Search '*.jpg')) { Tool "*.jpg 로 검색하지 못함" }
    else {
        $n0 = Cnt
        $hs0 = JKey 'ShowHidden'
        $s = SetT 'HiddenSystemCheckBox' (-not [bool]$hs0.Value)
        $t1 = $(if ($s) { WaitCount $n0 5000 $s.Sw } else { -1 }); $n1 = Cnt
        $s2 = SetT 'HiddenSystemCheckBox' ([bool]$hs0.Value)
        $t2 = $(if ($s2) { WaitCount $n1 5000 $s2.Sw } else { -1 }); [Drv]::Wait(500); $n2 = Cnt
        $on = -not [bool]$hs0.Value
        $nOn = $(if ($on) { $n1 } else { $n0 }); $nOff = $(if ($on) { $n0 } else { $n1 })
        if (Want 8) { Mark ($nOn -gt $nOff -and $n2 -eq $n0) ("*.jpg: 표시 끔 {0:N0}개 · 켬 {1:N0}개 (늘어난 숨김+시스템 {2}개) → 처음 상태로 되돌림 {3:N0}개 (기대: 켜면 늘고 되돌리면 처음과 같음)" -f $nOff, $nOn, ($nOn - $nOff), $n2) }
        if (Want 9) { Mark ($t1 -ge 0 -and $t2 -ge 0 -and $t1 -le 1500 -and $t2 -le 1500) ("[확인] 뒤 Enter 없이 결과 숫자가 바뀌기까지: 바꿀 때 {0} · 되돌릴 때 {1} (기대: 1.5초 안)" -f (T $t1), (T $t2)) }
    }
}

if ((Go) -and (@(19, 20, 21, 22, 23) | Where-Object { Want $_ }).Count) {
    ""
    "[19] 제외 폴더 입력창에 클릭으로 커서가 들어가고 입력된다 / [20][21] 제외 → 결과에서 즉시 사라짐 / [22] 속도"
    $ex0 = JKey 'Exclu'
    $ms0 = NMs
    if (-not (Search 'Windows')) { Tool "Windows 로 검색하지 못함" }
    else {
        $nA = Cnt
        $h = Open 'key'
        if ($h -eq [IntPtr]::Zero) { Tool "설정 창이 열리지 않음" }
        else {
            $v0 = [Drv]::ValueIn($h, 'ExcludedBox')
            $r = [Drv]::RectIn($h, 'ExcludedBox')
            [Drv]::LeftAt([int](($r[0] + $r[2]) / 2), [int](($r[1] + $r[3]) / 2)); [Drv]::Wait(300)
            $f = ([Drv]::FocusInfo() -split '\|')[1]
            [Drv]::Press(0x23, $false)
            foreach ($vk in 0x31, 0x32, 0x33) { [Drv]::Press([byte]$vk, $false); [Drv]::Wait(60) }
            [Drv]::Wait(300)
            $v1 = [Drv]::ValueIn($h, 'ExcludedBox')
            if (Want 19) { Mark ($f -eq 'ExcludedBox' -and $v1 -eq ($v0 + '123')) ("입력창 클릭 → 초점 '{0}' · 키보드로 123 입력 → 값 '{1}' (처음 '{2}') (기대: ExcludedBox · 끝에 123)" -f $f, $v1, $v0) }
            [void][Drv]::SetValueIn($h, 'ExcludedBox', 'WinSxS')
            $sw = Ok $h
            $tA = WaitCount $nA 5000 $sw; $nB = Cnt
            $ws = @(@([Drv]::VisNames() -split "`n") | Where-Object { $_ -match '\\WinSxS(\\| \|)' }).Count
            if (Want 20) { Mark ($tA -ge 0 -and $tA -le 1500 -and $nB -lt $nA) ("'WinSxS' 넣고 확인 → Enter 없이 {0} 만에 'Windows' 결과 {1:N0} → {2:N0} (WinSxS 안 {3:N0}개 빠짐) · 보이는 줄 중 WinSxS 경로 {4} (기대: 1.5초 안 · 줄어듦 · 0)" -f (T $tA), $nA, $nB, ($nA - $nB), $ws) }
            $h = Open 'key'
            [void][Drv]::SetValueIn($h, 'ExcludedBox', '  WinSxS ;   ProgramData  ')
            $sw = Ok $h
            $tB = WaitCount $nB 5000 $sw; $nC = Cnt
            $pd = @(@([Drv]::VisNames() -split "`n") | Where-Object { $_ -match '\\(WinSxS|ProgramData)(\\| \|)' }).Count
            $exv = JKey 'Exclu'
            if (Want 21) { Mark ($tB -ge 0 -and $nC -lt $nB -and $pd -eq 0) ("'  WinSxS ;   ProgramData  ' 넣고 확인 → {0} 만에 {1:N0} → {2:N0} · 보이는 줄 중 두 폴더 경로 {3} · 저장된 값 '{4}' (기대: 더 줄어듦 · 0)" -f (T $tB), $nB, $nC, $pd, (@($exv.Value) -join ' | ')) }
            if (Want 22) { $ms1 = NMs; Mark ($ms0 -gt 0 -and $ms1 -le [math]::Max($ms0 * 1.2, $ms0 + 30)) ("'n' 검색: 제외 없을 때 {0} ms · 두 폴더 제외 뒤 {1} ms (기대: 1.2배 또는 +30 ms 이하)" -f $ms0, $ms1); [void](Search 'Windows') }
            if (Want 23) {
                if (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
                else {
                    $w = Relaunch
                    if (-not $w) { Tool "앱을 다시 실행하지 못함 → 직접 실행해 주세요" }
                    else {
                        [void](Search 'Windows'); $nD = Cnt
                        $h = Open 'key'; $vD = [Drv]::ValueIn($h, 'ExcludedBox')
                        [void][Drv]::SetValueIn($h, 'ExcludedBox', '')
                        $sw = Ok $h
                        $tE = WaitCount $nD 5000 $sw; $nE = Cnt
                        Mark ($nD -eq $nC -and $vD -match 'WinSxS' -and $vD -match 'ProgramData' -and $nE -eq $nA) ("다시 켬 → 입력창 '{0}' · 'Windows' {1:N0}개 (끄기 전 {2:N0}) → 빈 칸으로 지움 → {3} 만에 {4:N0}개 (처음 {5:N0}) (기대: 제외 유지 · 지우면 처음 숫자)" -f $vD, $nD, $nC, (T $tE), $nE, $nA)
                    }
                }
            }
            else { $h = Open 'key'; [void][Drv]::SetValueIn($h, 'ExcludedBox', "$($ex0.Value)"); [void](Ok $h) }
        }
    }
}

if ((Go) -and (Want 7)) {
    ""
    "[7] '닫기 버튼을 누르면 트레이로 숨김' 토글이 동작한다 (켬: X 로 숨김 / 끔: X 로 종료)"
    $s = SetT 'TrayCheckBox' $true
    if (-not $s) { Tool "트레이 토글을 켜지 못함" }
    else {
        [Drv]::CloseWin($hwnd)
        $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::Vis($hwnd)) { [Drv]::Wait(100) }
        $hidA = -not [Drv]::Vis($hwnd); $aliveA = @(Procs).Count -eq 1
        Start-Process -FilePath $exe
        $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 8000 -and -not [Drv]::Vis($hwnd)) { [Drv]::Wait(100) }
        [Drv]::Wait(800); [void][Drv]::Fg($hwnd); [Drv]::Init($hwnd)
        $s2 = SetT 'TrayCheckBox' $false
        [Drv]::CloseWin($hwnd)
        $sw = [Diagnostics.Stopwatch]::StartNew(); while ($sw.ElapsedMilliseconds -lt 30000 -and @(Procs).Count -gt 0) { [Drv]::Wait(200) }
        $exitB = @(Procs).Count -eq 0
        $w = Relaunch
        if (-not $w) { Tool "앱을 다시 실행하지 못함 → 직접 실행해 주세요" }
        Mark ($hidA -and $aliveA -and $exitB) ("켬 → X: 창 숨김 {0} · 앱 실행 중 {1} / 끔 → X: 앱 종료 {2} (기대: True · True · True)" -f $hidA, $aliveA, $exitB)
    }
}

if ((Go) -and (@(10, 14, 15, 16, 17) | Where-Object { Want $_ }).Count) {
    ""
    "[14] '시작할 때 마지막 검색어 복원' 기본은 꺼짐 / [15][16] 켜고 재실행 → 그 검색어로 검색된 상태 (0건으로 뜨지 않음) / [17] 끄고 재실행 → 빈 검색창 / [10] 재시작 후 설정 유지"
    if (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
    else {
        $raw = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json
        $rk = @($raw.PSObject.Properties | Where-Object { $_.Name -match 'Restore' }) | Select-Object -First 1
        if ($rk) { $raw.PSObject.Properties.Remove($rk.Name) }
        [IO.File]::WriteAllText($cfg, ($raw | ConvertTo-Json -Depth 10), (New-Object Text.UTF8Encoding($false)))
        $w = Relaunch
        if (-not $w) { Tool "앱을 다시 실행하지 못함 → 직접 실행해 주세요" }
        else {
            $h = Open 'key'; $def = [Drv]::GetCheck($h, 'RestoreSearchCheckBox')
            if (Want 14) { Mark ($def -eq 0) ("설정 파일에서 이 항목을 지우고 실행 → 토글 '{0}' (기대: 꺼짐)" -f $(switch ($def) { 1 { '켜짐' } 0 { '꺼짐' } default { '없음' } })) }
            [void][Drv]::SetCheck($h, 'RestoreSearchCheckBox', $true); [void](Ok $h)
            [void](Search 'n'); $nq = Cnt
            if (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
            else {
                $saved = JKey 'Restore'
                $x = LaunchWait
                $zero = $false; $sw = [Diagnostics.Stopwatch]::StartNew(); $got = -1
                while ($sw.Elapsed.TotalSeconds -lt 60) {
                    $f = [Drv]::FooterText()
                    if ($f -match '^0\s*개\s*결과') { $zero = $true }
                    if ([Drv]::GetSearch() -eq 'n' -and (Cnt) -gt 1000) { $got = $sw.ElapsedMilliseconds; break }
                    [Drv]::Wait(50)
                }
                [Drv]::Wait(800); [void][Drv]::Fg($hwnd)
                $h = Open 'key'; $kept = [Drv]::GetCheck($h, 'RestoreSearchCheckBox')
                if (Want 15) { Mark ($got -ge 0) ("켜고 'n' 검색({0:N0}개) 뒤 종료 → 재실행: 검색창 '{1}' · {2} 만에 '{3}' (기대: 'n' 으로 검색된 상태)" -f $nq, [Drv]::GetSearch(), (T $got), [Drv]::FooterText()) }
                if (Want 16) { Mark ($got -ge 0 -and -not $zero) ("재실행하는 동안 하단에 '0 개 결과' 가 보였음 {0} (기대: False · 인덱싱이 끝난 뒤 검색)" -f $zero) }
                if (Want 10) { Mark ("$($saved.Value)" -eq 'True' -and $kept -eq 1) ("재시작 뒤 설정 파일 '{0}={1}' · 설정 창 토글 {2} (기대: True · 켜짐)" -f $saved.Name, $saved.Value, $kept) }
                [void][Drv]::SetCheck($h, 'RestoreSearchCheckBox', $false); [void](Ok $h)
                if (-not (ExitApp)) { Tool "앱을 메뉴로 종료하지 못함" }
                else {
                    $w = Relaunch
                    if (Want 17) { Mark ($w -and -not [Drv]::GetSearch()) ("끄고 종료 → 재실행: 검색창 '{0}' (기대: 비어 있음)" -f [Drv]::GetSearch()) }
                }
            }
        }
    }
}

""
"[정리] 설정 창 닫기 · 앱 종료 → 설정 파일을 처음 것으로 되돌림 → 다시 실행"
$sh = [Drv]::FindSettings($pid0, $hwnd); if ($sh -ne [IntPtr]::Zero) { Cancel $sh }
CloseDlgs
[void](CloseHist)
$restored = $false
if (ExitApp) {
    Copy-Item -LiteralPath $bak -Destination $cfg -Force
    $restored = $true
    $w = Relaunch
    if (-not $w) { "  앱을 다시 실행하지 못함 → 직접 실행해 주세요" }
}
else { "  앱을 종료하지 못해 설정 파일을 되돌리지 못함 → 백업 '$bak' 을 앱을 끈 뒤 '$cfg' 로 복사하세요" }
$j9 = J
$same = $j9 -and (($j9 | ConvertTo-Json -Depth 10 -Compress) -eq ((Get-Content -LiteralPath $bak -Raw -Encoding UTF8 | ConvertFrom-Json) | ConvertTo-Json -Depth 10 -Compress))
$diff = @(); if ($j9 -and -not $same) { $b9 = Get-Content -LiteralPath $bak -Raw -Encoding UTF8 | ConvertFrom-Json; foreach ($pr in $b9.PSObject.Properties) { if (($pr.Value | ConvertTo-Json -Depth 5 -Compress) -ne ($j9.($pr.Name) | ConvertTo-Json -Depth 5 -Compress)) { $diff += $pr.Name } } }
Mark ($restored -and ($same -or @($diff | Where-Object { $_ -notmatch 'Window|Width|Height|Left|Top|Col|Zoom|Last' }).Count -eq 0)) ("설정 파일 되돌림 {0} · 다시 실행 뒤 처음과 같음 {1}{2} / 검색 기록 {3}→{4}개 / 정렬 {5}/{6}" -f $restored, $same, $(if ($diff.Count) { " (다른 키: $($diff -join ', '))" } else { '' }), $h0.Count, @($j9.SearchHistory | Where-Object { $_ }).Count, $j9.SortColumn, $j9.SortAscending)
if ($restored -and $same) { Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue }

""
if ($script:tool + $script:tool2 -gt 0) { "판정 보류: 스크립트 문제 $($script:tool + $script:tool2)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { if ($Only) { "판정: 정상 - [$Only] 항목이 기대대로 동작한다" } else { "판정: 정상 - 9장 설정 26개 항목이 모두 기대대로 동작한다" } }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
