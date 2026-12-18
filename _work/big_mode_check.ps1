param([int]$Sec = 60)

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
}
'@

function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '선택') { return 0 }; return (Num $t) }

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" }
}
function Tool([string]$msg) {
    $script:tool++
    Write-Host "  [스크립트 문제] $msg"
    Write-Host ("    상태: 검색어 '{0}' / 하단 '{1}' / 초점 '{2}' / 맨 앞 창 '{3}'" -f [Drv]::GetSearch(), [Drv]::FooterText(), [Drv]::FocusId(), [Drv]::FgTitle())
}

$pid0 = $p.Id
$N = 2500
$dir = 'D:\HdrTracer_bm_test'
$drop1 = Join-Path $env:TEMP 'HdrTracer_drop1'
$drop2 = Join-Path $env:TEMP 'HdrTracer_drop2'
$Mark0 = '__hdr_bigmode_check__'
$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'

function GetSort { try { $j = Get-Content -LiteralPath $cfg -Raw -Encoding UTF8 | ConvertFrom-Json; return "$($j.SortColumn)/$($j.SortAscending)" } catch { return '?' } }
function SetSortTo([string]$col, [bool]$asc) {
    $hdr = @{ Date = 'HdrDate'; Size = 'HdrSize'; Name = 'HdrName'; Path = 'HdrPath'; Drive = 'HdrDrive' }
    for ($i = 0; $i -lt 3 -and (GetSort) -ne "$col/$asc"; $i++) { [void][Drv]::Fg($hwnd); [Drv]::ClickId($hdr[$col]); [Drv]::Wait(1500) }
    return (GetSort) -eq "$col/$asc"
}

function Lit { [Drv]::Park(); [Drv]::Wait(200); return ,([Drv]::Lit()) }
function Show($l) { if ($l.Count) { return (($l | ForEach-Object { $_ + 1 }) -join ', ') + '번째 줄' } else { return '없음' } }
function AllSlots { return ,@(0..([Drv]::SlotCount - 1)) }
function Same($a, $b) { return (($a -join ',') -eq ($b -join ',')) }
function Without($all, [int]$k) { return ,@($all | Where-Object { $_ -ne $k }) }

function WaitFooter([string]$prev, [int]$ms) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt $ms) { [Drv]::Wait(10); if ([Drv]::FooterText() -ne $prev) { break } }
    $t = $sw.ElapsedMilliseconds
    [Drv]::Wait(250)
    return $t
}

function Search([string]$q, [int]$want) {
    $prev = [Drv]::FooterText()
    if ($prev -match '결과|선택') { [void][Drv]::SetSearch(''); [Drv]::Wait(800) }
    if (-not [Drv]::SetSearch($q)) { return $false }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 30000) {
        [Drv]::Wait(200)
        $t = [Drv]::FooterText()
        if ($t -match '결과' -and (Num $t) -eq $want) { [Drv]::Wait(800); return $true }
    }
    return $false
}

function BigFromTop {
    [void][Drv]::Fg($hwnd)
    [void][Drv]::ScrollTop(); [Drv]::Wait(300)
    [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
    $prev = [Drv]::FooterText()
    [Drv]::Press(0x23, $true)
    $ms = WaitFooter $prev 5000
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 5000 -and (SelCount) -ne $script:total) { [Drv]::Wait(20) }
    return $ms
}

function Key([byte]$vk, [bool]$shift) {
    $prev = [Drv]::FooterText()
    [Drv]::Press($vk, $shift)
    return (WaitFooter $prev 2000)
}

function Clip([scriptblock]$act) {
    Set-Clipboard -Value $Mark0
    & $act
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 8000) {
        [Drv]::Wait(150)
        $c = $null; try { $c = Get-Clipboard -Raw -ErrorAction Stop } catch { }
        if ($c -and $c -ne $Mark0) { return $c }
    }
    return $null
}
function Lines([string]$c) { if (-not $c) { return @() }; return @($c -split "`r?`n" | Where-Object { $_ -ne '' }) }

function NoticeWait {
    $t = [Drv]::FooterText()
    if ($t -match '선택|결과') { return }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::FooterText() -eq $t) { [Drv]::Wait(100) }
    [Drv]::Wait(300)
}

function OpenDrop([string]$path, [int]$left, [int]$top, [int]$w, [int]$h) {
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    Start-Process explorer.exe -ArgumentList "`"$path`""
    $url = 'file:///' + ($path -replace '\\', '/')
    $sh = New-Object -ComObject Shell.Application
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000) {
        Start-Sleep -Milliseconds 300
        foreach ($win in @($sh.Windows())) {
            try {
                if ($win.LocationURL -and [uri]::UnescapeDataString($win.LocationURL) -ieq $url) {
                    $win.Left = $left; $win.Top = $top; $win.Width = $w; $win.Height = $h
                    Start-Sleep -Milliseconds 600
                    return $win
                }
            } catch { }
        }
    }
    return $null
}

function DragTest([string]$what, [string]$drop, [int]$expect) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $appR = [Drv]::RectOf('ResultsList')
    $w = 520; $h = 420
    $left = if ($appR.Left - $vs.Left -ge $w + 20) { [int]($appR.Left - $w - 10) } else { [int][math]::Min($vs.Right - $w, $appR.Right + 10) }
    $top = [int][math]::Max($vs.Top, $appR.Top)
    $win = OpenDrop $drop $left $top $w $h
    if (-not $win) { Tool "$what`: 탐색기 창을 열지 못함"; return }
    [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
    [Drv]::Drag(3, $left + [int]($w / 2), $top + [int]($h * 0.6))
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $cnt = 0
    while ($sw.ElapsedMilliseconds -lt 60000) {
        Start-Sleep -Milliseconds 500
        $cnt = @(Get-ChildItem -LiteralPath $drop -File -ErrorAction SilentlyContinue).Count
        if ($cnt -ge $expect) { break }
        if ($sw.ElapsedMilliseconds -gt 8000 -and $cnt -eq 0) { break }
    }
    Start-Sleep -Milliseconds 800
    $cnt = @(Get-ChildItem -LiteralPath $drop -File -ErrorAction SilentlyContinue).Count
    $src = @(Get-ChildItem -LiteralPath $dir -File -ErrorAction SilentlyContinue).Count
    Mark ($cnt -eq $expect -and $src -eq $N) ("{0}: 탐색기로 끌어 놓기 → 복사된 파일 {1:N0}개 / 원래 폴더 {2:N0}개 (기대: {3:N0} / {4:N0}, {5:N1}초)" -f $what, $cnt, $src, $expect, $N, $sw.Elapsed.TotalSeconds)
    try { $win.Quit() } catch { }
    [void][Drv]::Fg($hwnd); [Drv]::Wait(500)
}

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 4분). 클립보드 내용이 바뀐다"
">>> $dir 에 시험 파일 $N 개를 만들고 그것만 검색한다 (2,000개가 넘어 앱이 직접 처리하는 대량 선택이 된다)"
">>> Del 대화 상자는 항상 [취소] 로 닫는다. 끌어 놓기는 $drop1 · $drop2 로 복사한다. 끝나면 모두 지우고 정렬 · 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
Add-Type -AssemblyName System.Windows.Forms
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::Footer -or -not [Drv]::ListEl -or -not [Drv]::SearchEl) { "앱의 하단 문구 · 결과 목록 · 검색창을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함"; return }
if ([Drv]::IsZoomed($hwnd)) { "창이 최대화되어 있음 → 이전 크기로 되돌린 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 12) { "목록에 보이는 줄이 $([Drv]::SlotCount)개뿐 → 창을 키우고 다시 실행"; return }
$orig = [Drv]::GetSearch(); if (-not $orig) { $orig = 'n' }
$sort0 = GetSort
foreach ($d in @($dir, $drop1, $drop2)) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force } }
New-Item -ItemType Directory -Path $dir -Force | Out-Null
for ($i = 1; $i -le $N; $i++) { [IO.File]::WriteAllText((Join-Path $dir ('bigsel_{0:D4}.txt' -f $i)), 'x') }
"시험 파일 $N 개 만듦 / 처음 정렬 $sort0 / 검색어 '$orig'"
$script:otherH = [Drv]::OpenOther()
[void][Drv]::Fg($hwnd)
Start-Sleep -Seconds 2
if (-not (SetSortTo 'Name' $true)) { Tool '이름 오름차순으로 맞추지 못함' }
if (-not (Search 'bigsel_' $N)) { Tool "'bigsel_' 검색 결과가 $N 개가 되지 않음" }
$script:total = $N
[Drv]::StartPing($hwnd)

if ($script:tool -eq 0) {
    "[1] 맨 위 클릭 → Shift+End → 바로 강조 · 맨 아래 행에 포커스 → ↑ → 바로 위 행 하나만"
    $ms = BigFromTop
    $l = Lit
    $bottom = if ($l.Count) { ($l | Measure-Object -Maximum).Maximum } else { -1 }
    $full = @(0..([math]::Max(0, $bottom)))
    Mark ((SelCount) -eq $N) ("Shift+End: 선택 {0:N0}개 / 하단 바뀌기까지 {1:N0}ms (기대: {2:N0}개)" -f (SelCount), $ms, $N)
    Mark ($bottom -ge [Drv]::SlotCount - 2 -and (Same $l $full)) ("Shift+End 뒤 보이는 줄 모두 강조 {0} (강조 {1}줄, 맨 아래 행 = {2}번째 줄)" -f $(if (Same $l $full) { '예' } else { '아니오' }), $l.Count, ($bottom + 1))
    $f = [Drv]::FocusId()
    Mark ($f -like '(ListItem*') ("Shift+End 뒤 초점: {0} (기대: 행 ListItem)" -f $f)
    $ms = Key 0x26 $false
    $l = Lit
    Mark ((SelCount) -eq 1 -and (Same $l @($bottom - 1))) ("↑ → 선택 {0}개, 강조 {1} / {2:N0}ms (기대: 1개, 바로 위 {3}번째 줄)" -f (SelCount), (Show $l), $ms, $bottom)

    "[1-2] Shift+End → Shift+↑ → 맨 아래 한 줄만 풀리고 개수가 1 준다"
    [void](BigFromTop)
    $ms = Key 0x26 $true
    $l = Lit
    Mark ((SelCount) -eq $N - 1 -and (Same $l (Without $full $bottom))) ("Shift+↑ → 선택 {0:N0}개, 맨 아래 줄 강조 {1} / {2:N0}ms (기대: {3:N0}개, 풀림)" -f (SelCount), $(if ($l -contains $bottom) { '남음' } else { '풀림' }), $ms, ($N - 1))

    "[2] 대량 선택 뒤 재검색 → 화면 멈춤이 짧고 선택 개수가 유지된다"
    [void](BigFromTop)
    $vb = [Drv]::ViewSize()
    [Drv]::ResetPing()
    $nf = Join-Path $dir 'bigsel_new.txt'
    [IO.File]::WriteAllText($nf, 'x')
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::ViewSize() -eq $vb) { [Drv]::Wait(20) }
    [Drv]::Wait(1500)
    Mark ([Drv]::PingMax -lt 500 -and [Drv]::PingHung -eq 0 -and (SelCount) -eq $N) ("재검색 {0:N0}ms 뒤: 화면 멈춤 최대 {1:N0}ms / 선택 {2:N0}개 (기대: 500ms 미만 / {3:N0}개 그대로, 새 파일은 선택 안 됨)" -f $sw.ElapsedMilliseconds, [Drv]::PingMax, (SelCount), $N)
    $vb = [Drv]::ViewSize()
    Remove-Item -LiteralPath $nf -Force
    $sw.Restart(); while ($sw.ElapsedMilliseconds -lt 10000 -and [Drv]::ViewSize() -eq $vb) { [Drv]::Wait(20) }
    [Drv]::Wait(1500)

    "[3] 대량 선택 중 Ctrl+클릭 → 그 행만 풀리고 개수가 1 준다"
    [void](BigFromTop)
    [Drv]::ClickSlot(3, $true); [Drv]::Wait(600)
    $l = Lit
    $want = Without $full 3
    Mark ((SelCount) -eq $N - 1 -and (Same $l $want)) ("Ctrl+클릭 → 선택 {0:N0}개, 강조 {1}줄 · 4번째 줄 {2} (기대: {3:N0}개, 4번째 줄만 풀림)" -f (SelCount), $l.Count, $(if ($l -contains 3) { '남음' } else { '풀림' }), ($N - 1))

    "[4] 선택된 행에 마우스를 올려도 파란색 · 스크롤해도 강조가 뒤섞이지 않는다"
    [Drv]::HoverSlot(6)
    $h = [Drv]::Lit()
    Mark ($h -contains 6) ("7번째 줄에 마우스를 올린 동안 강조 {0} (기대: 유지)" -f $(if ($h -contains 6) { '유지' } else { '사라짐' }))
    [Drv]::Park()
    [void][Drv]::ScrollTo(50); [Drv]::Wait(500)
    $mid = Lit
    [void][Drv]::ScrollTo(100); [Drv]::Wait(500)
    $l = Lit
    Mark ((Same $mid (AllSlots)) -and (Same $l $want)) ("가운데로 스크롤: 강조 {0}/{1}줄 · 다시 맨 아래: 4번째 줄만 풀림 {2} (기대: 모두 강조 · 예)" -f $mid.Count, [Drv]::SlotCount, $(if (Same $l $want) { '예' } else { '아니오 (' + (Show $l) + ')' }))

    "[5] Ctrl+Shift+C · 우클릭 → 경로 복사 · Del 이 선택한 개수 전체를 대상으로 한다 / 우클릭해도 선택 유지"
    $c1 = Clip { [Drv]::CtrlShift(0x43) }
    Mark ((Lines $c1).Count -eq $N - 1) ("Ctrl+Shift+C → {0:N0}줄 (기대: {1:N0})" -f (Lines $c1).Count, ($N - 1))
    NoticeWait
    [Drv]::RightSlot(6)
    $m = [Drv]::WaitMenu($pid0, $hwnd, 1500)
    $keep = SelCount
    Mark ($null -ne $m -and $keep -eq $N - 1) ("선택된 행 우클릭 → 메뉴 {0} / 선택 {1:N0}개 (기대: 뜸 / {2:N0}개 그대로)" -f $(if ($m) { '뜸' } else { '안 뜸' }), $keep, ($N - 1))
    if ($m) {
        $c2 = Clip { [void][Drv]::ClickMenuItem($m, '경로 복사') }
        Mark ((Lines $c2).Count -eq $N - 1 -and $c2 -eq $c1) ("우클릭 → 경로 복사 → {0:N0}줄, Ctrl+Shift+C 와 {1}" -f (Lines $c2).Count, $(if ($c2 -eq $c1) { '같음' } else { '다름' }))
        NoticeWait
    }
    [void][Drv]::Fg($hwnd)
    if ([Drv]::GetSearch() -eq 'bigsel_') {
        [Drv]::Press(0x2E, $false)
        $hd = [Drv]::WaitConfirm($pid0, $hwnd, 4000)
        if ($hd -eq [IntPtr]::Zero) { Mark $false 'Del → 삭제 대화 상자가 뜨지 않음' }
        else {
            $txt = [Drv]::DlgText($hd)
            $closed = [Drv]::CancelConfirm($hd, $pid0, $hwnd)
            $mm = [regex]::Match($txt, '선택한\s*([\d,]+)\s*개')
            $got = if ($mm.Success) { [int]($mm.Groups[1].Value -replace ',', '') } else { -1 }
            $left = @(Get-ChildItem -LiteralPath $dir -File).Count
            Mark ($closed -and $got -eq $N - 1 -and $left -eq $N) ("Del → 대화 상자 대상 {0:N0}개 → 취소 / 시험 파일 {1:N0}개 그대로 (기대: {2:N0} / {3:N0})" -f $got, $left, ($N - 1), $N)
            if (-not $closed) { Tool '삭제 대화 상자를 취소로 닫지 못함 → 직접 [취소] 를 눌러 주세요' }
        }
    }

    "[6] 한 행 일반 클릭 → 대량 선택이 풀리고 그 행만 · ↓ 가 그 행부터"
    [void][Drv]::Fg($hwnd)
    [Drv]::ClickSlot(2, $false); [Drv]::Wait(700)
    $l = Lit
    Mark ((SelCount) -eq 1 -and (Same $l @(2))) ("일반 클릭 → 선택 {0}개, 강조 {1} (기대: 1개, 3번째 줄)" -f (SelCount), (Show $l))
    [void](Key 0x28 $false)
    $l = Lit
    Mark ((SelCount) -eq 1 -and (Same $l @(3))) ("↓ → 강조 {0} (기대: 4번째 줄)" -f (Show $l))

    "[7] Esc → 선택이 풀린다"
    [void](BigFromTop)
    [void](Key 0x1B $false)
    $l = Lit
    Mark ((SelCount) -eq 0 -and $l.Count -eq 0) ("Esc → 선택 {0}개, 강조 {1}" -f (SelCount), (Show $l))

    "[8] 최소화 · 최대화 · 이전 크기 · 다른 앱 전환 → 선택 · 포커스 · ↓ 이동이 유지된다"
    [void](BigFromTop)
    $cur = $N
    foreach ($op in @('최소화 → 복원', '최대화', '이전 크기', '다른 앱 전환 → 돌아옴')) {
        switch ($op) {
            '최소화 → 복원' { [void][Drv]::Minimize($hwnd); [Drv]::Wait(800); [void][Drv]::Fg($hwnd); [Drv]::Wait(900) }
            '최대화' { [Drv]::ClickId('MaximizeButton'); [Drv]::Wait(1200); [Drv]::Init($hwnd); [Drv]::SetMain($hwnd); [Drv]::Wait(300) }
            '이전 크기' { [Drv]::ClickId('MaximizeButton'); [Drv]::Wait(1200); [Drv]::Init($hwnd); [Drv]::SetMain($hwnd); [Drv]::Wait(300) }
            '다른 앱 전환 → 돌아옴' { [void][Drv]::Fg($script:otherH); [Drv]::ClickOther(); [Drv]::Wait(800); [void][Drv]::Fg($hwnd); [Drv]::Wait(900) }
        }
        $c = SelCount
        $f = [Drv]::FocusId()
        [void](Key 0x26 $true)
        $c2 = SelCount
        Mark ($c -eq $cur -and $c2 -eq $cur - 1) ("{0}: 선택 {1:N0}개 / 초점 {2} / Shift+↑ 뒤 {3:N0}개 (기대: {4:N0} / 행 / {5:N0})" -f $op, $c, $f, $c2, $cur, ($cur - 1))
        $cur = $c2
    }
    if ([Drv]::IsZoomed($hwnd)) { [Drv]::ClickId('MaximizeButton'); [Drv]::Wait(1200); [Drv]::Init($hwnd); [Drv]::SetMain($hwnd) }

    "[9] '수정 날짜' 헤더로 정렬해도 선택된 항목이 유지된다"
    [void](BigFromTop)
    [void](Key 0x26 $true)
    $c = SelCount
    [Drv]::ClickId('HdrDate'); [Drv]::Wait(2000)
    $c2 = SelCount
    Mark ($c2 -eq $c) ("수정 날짜 헤더 클릭 → 선택 {0:N0}개 (기대: {1:N0}개 그대로, 정렬 {2})" -f $c2, $c, (GetSort))
    [void](SetSortTo 'Name' $true)
    Mark ((SelCount) -eq $c) ("이름 헤더로 되돌림 → 선택 {0:N0}개 (기대: {1:N0})" -f (SelCount), $c)

    "[10] 결과가 적을 때(2,000개 이하) Shift+End · Shift+클릭이 이전과 같다"
    if (-not (Search 'bigsel_00' 99)) { Tool "'bigsel_00' 검색 결과가 99개가 되지 않음" }
    else {
        $script:total = 99
        [void](BigFromTop)
        Mark ((SelCount) -eq 99) ("99개 결과 Shift+End → 선택 {0}개 (기대: 99)" -f (SelCount))
        [void][Drv]::ScrollTop(); [Drv]::Wait(300)
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::ShiftClickSlot(5); [Drv]::Wait(500)
        $l = Lit
        Mark ((SelCount) -eq 6 -and (Same $l @(0..5))) ("1번째 클릭 → 6번째 Shift+클릭 → 선택 {0}개, 강조 {1} (기대: 6개, 1~6번째 줄)" -f (SelCount), (Show $l))
    }

    "[11] 대량 선택 · Ctrl+A 를 탐색기로 끌어 놓으면 복사된다"
    if (Search 'bigsel_' $N) {
        $script:total = $N
        [void](BigFromTop)
        [void][Drv]::ScrollTop(); [Drv]::Wait(400)
        DragTest 'Shift+End 대량 선택' $drop1 $N
        Remove-Item -LiteralPath $drop1 -Recurse -Force -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 2
        [void][Drv]::Fg($hwnd)
        if (-not (Search 'bigsel_' $N)) { Tool "복사본을 지운 뒤 'bigsel_' 결과가 $N 개로 돌아오지 않음" }
        [Drv]::ClickSlot(0, $false); [Drv]::Wait([Drv]::ClickGap)
        [Drv]::Ctrl(0x41); [Drv]::Wait(800)
        if ((SelCount) -ne $N) { Tool "Ctrl+A 뒤 선택 $(SelCount)개" } else { DragTest 'Ctrl+A' $drop2 $N }
    } else { Tool "'bigsel_' 로 돌아가지 못함" }
}

"[정리] 확인용 창 · 시험 파일 지우기 · 정렬 · 검색어 되돌림"
[Drv]::StopPing()
if ([Drv]::FindConfirm($pid0, $hwnd) -ne [IntPtr]::Zero) { "  ※ 삭제 대화 상자가 떠 있음 → 직접 [취소] 를 눌러 주세요. 시험 폴더는 지우지 않음" }
else { foreach ($d in @($dir, $drop1, $drop2)) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
[Drv]::CloseOther()
[void][Drv]::Fg($hwnd)
$p0 = $sort0 -split '/'
if ($sort0 -ne '?') { [void](SetSortTo $p0[0] ($p0[1] -eq 'True')) }
[void][Drv]::SetSearch($orig)
"  정렬 $(GetSort) / 검색어 '$orig'"

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 2,000개 넘는 대량 선택의 강조 · 포커스 · 키 이동 · 재검색 · Ctrl+클릭 · 복사 · 삭제 · 끌어 놓기 · 창 조작 · 정렬이 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
