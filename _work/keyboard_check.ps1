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
function KbNo([string]$s) { $m = [regex]::Match($s, 'hdrkb_(\d{4})\.txt'); if ($m.Success) { return [int]$m.Groups[1].Value } else { return -1 } }
function SelNo { $t = [Drv]::SelTexts(); if (@($t -split "`n").Count -ne 1) { return -1 }; return (KbNo $t) }
function IdxOf([int]$no) { if ($no -lt 0) { return -1 }; if ($script:asc) { return $no - 1 } else { return $NF - $no } }
function NameOfIdx([int]$i) { if ($script:asc) { return ('hdrkb_{0:D4}.txt' -f ($i + 1)) } else { return ('hdrkb_{0:D4}.txt' -f ($NF - $i)) } }
function SelIdx { return (IdxOf (SelNo)) }
function FilesLeft { return @(Get-ChildItem -LiteralPath $dir -File -Filter 'hdrkb_*.txt' -ErrorAction SilentlyContinue).Count }
function Safe {
    if ([Drv]::GetSearch() -ne $Q1) { Tool "검색어가 시험용이 아님 ('$([Drv]::GetSearch())') → 안전을 위해 Del 을 누르지 않음"; return $false }
    if ([Drv]::GetForegroundWindow() -ne $hwnd) { Tool '앱이 맨 앞이 아님 → 안전을 위해 Del 을 누르지 않음'; return $false }
    return $true
}
function DelTry([string]$what, [int]$count, [string]$name) {
    if (-not (Safe)) { return }
    [Drv]::Press(0x2E, $false)
    $h = [Drv]::WaitConfirm($pid0, $hwnd, 3000)
    if ($h -eq [IntPtr]::Zero) { Mark $false "$what → Delete → 삭제 확인 창이 뜨지 않음 (기대: 뜬다)"; return }
    $txt = [Drv]::DlgText($h)
    if (-not [Drv]::CancelConfirm($h, $pid0, $hwnd)) { Tool '삭제 확인 창을 [취소] 로 닫지 못함 → 직접 [취소] 를 눌러 주세요'; return }
    $left = FilesLeft
    if ($count -eq 1) { $ok = $txt -match '휴지통' -and $txt -match [regex]::Escape($name) }
    else { $m = [regex]::Match($txt, '([\d,]+)\s*개'); $ok = $txt -match '휴지통' -and $m.Success -and [int]($m.Groups[1].Value -replace ',', '') -eq $count }
    Mark ($ok -and $left -eq $NF) ("{0} → Delete → 확인 창: '{1}' → [취소] → 시험 파일 {2:N0}개 그대로 (기대: 휴지통 확인 문구 · {3} · {4:N0}개)" -f $what, $txt, $left, $(if ($count -eq 1) { $name } else { '{0:N0}개' -f $count }), $NF)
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

$cfg = Join-Path $env:LOCALAPPDATA 'HdrTracer\settings.json'
$dir = 'D:\HdrTracer kb test'
$openFile = Join-Path $dir 'hdrop.hdrkb'
$flag = Join-Path $env:TEMP 'hdr_kbopen.flag'
$pid0 = $p.Id
$NF = 2500
$Q1 = 'hdrkb_ "' + $dir + '\"'
$Q2 = '*.hdrkb "' + $dir + '\"'
$Mark0 = '__hdr_kb_check__'
$exe = $null
try { $exe = $p.MainModule.FileName } catch { }
if (-not $exe -or -not (Test-Path -LiteralPath $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
$script:asc = $true

">>> 앱을 켜 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 2분)"
">>> '$dir' 에 시험 파일 $NF 개 (hdrkb_0001~$NF.txt) 와 hdrop.hdrkb 를 만들어 그것만 검색한다"
">>> Enter 확인용으로 .hdrkb 를 '열면 표시 파일을 만드는' 연결을 잠시 등록한다 (현재 사용자만, 끝나면 지운다). 열릴 때 명령 창이 잠깐 보인다"
">>> 삭제 확인 창 · 이름 바꾸기 창은 항상 [취소] 로 닫는다. 클립보드를 쓰고, 처음 글자 내용은 끝나면 되돌린다"
">>> Esc 3단계에서 창이 트레이로 숨으면 앱을 다시 실행해 창을 띄운다"
">>> 끝나면 시험 폴더 · 연결을 지우고, 기록에 새로 들어간 검색어를 지우고, 검색어를 되돌린다"
Read-Host "준비됐으면 Enter"
[Drv]::Init($hwnd)
[Drv]::SetMain($hwnd)
if (-not [Drv]::SearchEl -or -not [Drv]::Footer -or -not [Drv]::ListEl) { "검색창 · 하단 · 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
if ([Drv]::SlotCount -lt 11) { "결과 목록에 보이는 줄이 $([Drv]::SlotCount)개 → 창을 키워 11줄 넘게 보이게 한 뒤 다시 실행"; return }
if ([Drv]::FindConfirm($pid0, $hwnd) -ne [IntPtr]::Zero) { "앱에 확인 창이 떠 있음 → 닫고 다시 실행"; return }
if (Test-Path 'HKCU:\Software\Classes\.hdrkb') { "HKCU\Software\Classes\.hdrkb 가 이미 있음 → 이 스크립트가 만든 것이 아니면 확인 후 다시 실행"; return }
$q0 = [Drv]::GetSearch()
$h0 = Hist
if (-not $script:histOk) { "설정 파일($cfg)을 읽지 못해 처음 검색 기록을 알 수 없음 → 시작하지 않음"; return }
$newQ = @(@($Q1, $Q2) | Where-Object { $h0 -notcontains $_ })
if ($h0.Count + $newQ.Count -gt 10) { "검색 기록 $($h0.Count)개에 새 검색어 $($newQ.Count)개를 넣으면 10개를 넘어 오래된 기록이 밀려 사라진다 → 기록을 $($h0.Count + $newQ.Count - 10)개 지우고 다시 실행"; return }
$clip0 = $null
try { $clip0 = Get-Clipboard -Raw } catch { }
"처음: 검색어 '$q0' / 검색 기록 $($h0.Count)개 / 정렬 $(GetSort)"

Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
[IO.Directory]::CreateDirectory($dir) | Out-Null
$t0 = (Get-Date).Date.AddDays(-30)
for ($i = 1; $i -le $NF; $i++) {
    $fp = Join-Path $dir ('hdrkb_{0:D4}.txt' -f $i)
    [IO.File]::WriteAllText($fp, 'x')
    [IO.File]::SetLastWriteTime($fp, $t0.AddMinutes($i))
    [IO.File]::SetCreationTime($fp, $t0.AddMinutes($i))
}
[IO.File]::WriteAllText($openFile, 'x')
New-Item -Path 'HKCU:\Software\Classes\.hdrkb' -Value 'hdrkbfile' -Force | Out-Null
New-Item -Path 'HKCU:\Software\Classes\hdrkbfile\shell\open\command' -Value ('cmd.exe /c type nul > "' + $flag + '"') -Force | Out-Null
[Drv]::AssocChanged()
[Drv]::Wait(3000)

if (-not (Search $Q1)) { Tool "$Q1 로 검색하지 못함" } elseif ((Cnt) -ne $NF) { Tool "$Q1 결과가 $(Cnt) 개 (기대: $NF)" }
if (Go) {
    $first = KbNo ([Drv]::TextAt(0))
    if ($first -eq 1) { $script:asc = $true } elseif ($first -eq $NF) { $script:asc = $false } else { Tool "첫 줄이 hdrkb_0001 / hdrkb_$NF 이 아님 ('$([Drv]::TextAt(0))')" }
}

if (Go) {
    ""
    "[1] 검색창에서 ↓ → 결과 첫 항목으로 선택이 이동한다"
    Unsel
    [void][Drv]::Fg($hwnd)
    [void][Drv]::FocusSearch()
    [void](CloseHist)
    $f0 = [Drv]::FocusId()
    if ($f0 -ne 'SearchBox' -or [Drv]::HistoryOpen($pid0, $hwnd)) { Tool "검색창에 초점을 두지 못함 (초점 '$f0' · 기록 창 $([Drv]::HistoryOpen($pid0, $hwnd)))" }
    else {
        [Drv]::Press(0x28, $false); [Drv]::Wait(500)
        $l = Lits; $fo = [Drv]::FocusId(); $si = SelIdx
        Mark ($l -eq '0' -and $si -eq 0 -and $fo -like '(ListItem*') ("검색창(초점 '{0}')에서 ↓ → 강조 {1} · 선택 {2} · 초점 '{3}' (기대: 1번째 줄 · {4} · 목록 행)" -f $f0, (RowsTxt $l), (NameOfIdx $si), $fo, (NameOfIdx 0))
    }
}

if (Go) {
    ""
    "[2] ↑/↓로 선택이 정확히 한 칸씩 이동한다 (길게 눌러도 맨 위로 점프하지 않는다)"
    for ($i = 0; $i -lt 5; $i++) { [Drv]::Press(0x28, $false); [Drv]::Wait(150) }
    [Drv]::Wait(300); $a = SelIdx
    for ($i = 0; $i -lt 2; $i++) { [Drv]::Press(0x26, $false); [Drv]::Wait(150) }
    [Drv]::Wait(300); $b = SelIdx
    Mark ($a -eq 5 -and $b -eq 3) ("↓ 5번 → {0}번째 항목 · ↑ 2번 → {1}번째 항목 (기대: 6 · 4번째)" -f ($a + 1), ($b + 1))
    [Drv]::Hold(0x28, 80, 30); [Drv]::Wait(1500)
    $c = SelIdx; $fc = [Drv]::FocusId(); $lc = Lits; $uc = [Drv]::SelUia()
    Mark ($c -eq 83 -and $uc -eq 1 -and $lc -and $fc -like '(ListItem*') ("↓ 를 길게 (키 반복 80번) → {0}번째 항목 · 선택 {1}개 · 화면 강조 {2} · 초점 '{3}' (기대: 84번째 · 1개 · 보임 · 목록 행)" -f ($c + 1), $uc, (RowsTxt $lc), $fc)
    [Drv]::Hold(0x26, 83, 30); [Drv]::Wait(1500)
    $d = SelIdx; $fd = [Drv]::FocusId(); $ld = Lits
    Mark ($d -eq 0 -and $ld -eq '0' -and $fd -like '(ListItem*') ("↑ 를 길게 (키 반복 83번) → {0}번째 항목 · 강조 {1} · 초점 '{2}' (기대: 1번째 · 1번째 줄 · 아직 목록 행)" -f ($d + 1), (RowsTxt $ld), $fd)
}

if (Go) {
    ""
    "[3] 첫 행에서 ↑ → 검색창으로 포커스가 돌아온다"
    $fb = [Drv]::FocusId()
    [Drv]::Press(0x26, $false); [Drv]::Wait(500)
    $fa = [Drv]::FocusId(); $sa = [Drv]::GetSearch()
    Mark ($fa -eq 'SearchBox' -and $sa -eq $Q1) ("1번째 줄(초점 '{0}')에서 ↑ → 초점 '{1}' · 검색어 그대로 {2} (기대: SearchBox · True)" -f $fb, $fa, ($sa -eq $Q1))
    [void](CloseHist)
}

if (Go) {
    ""
    "[9] Shift+클릭 / Ctrl+클릭으로 다중 선택이 된다"
    Unsel
    Click 1; ShiftClick 4
    $c1 = WaitSel 4; $l1 = Lits
    CtrlClick 6
    $c2 = WaitSel 5; $l2 = Lits
    CtrlClick 2
    $c3 = WaitSel 4; $l3 = Lits
    Mark ($c1 -eq 4 -and $l1 -eq '1,2,3,4' -and $c2 -eq 5 -and $l2 -eq '1,2,3,4,6' -and $c3 -eq 4 -and $l3 -eq '1,3,4,6') ("2번째 클릭 → 5번째 Shift+클릭: {0}개 {1} → 7번째 Ctrl+클릭: {2}개 {3} → 3번째 Ctrl+클릭(풀기): {4}개 {5} (기대: 4개 2~5 → 5개 +7 → 4개 3번째 빠짐)" -f $c1, (RowsTxt $l1), $c2, (RowsTxt $l2), $c3, (RowsTxt $l3))
}

if (Go) {
    ""
    "[10] Esc 1단계: 목록에 선택이 있을 때 → 강조가 사라지고 검색창으로 포커스 이동 (하단 'N개 선택' → 원래 결과 문구)"
    $fs = [Drv]::FooterText()
    [Drv]::Press(0x1B, $false); [Drv]::Wait(600)
    $ft = [Drv]::FooterText(); $l = Lits; $fo = [Drv]::FocusId(); $u = [Drv]::SelUia(); $sq = [Drv]::GetSearch()
    Mark ($ft -match '^[\d,]+\+?\s*개\s*결과' -and (Cnt) -eq $NF -and -not $l -and $u -eq 0 -and $fo -eq 'SearchBox' -and $sq -eq $Q1) ("'{0}' 에서 Esc → 하단 '{1}' · 강조 {2} · 선택 {3} · 초점 '{4}' · 검색어 그대로 {5} (기대: '{6:N0} 개 결과' · 없음 · 0 · SearchBox · True)" -f $fs, $ft, (RowsTxt $l), $u, $fo, ($sq -eq $Q1), $NF)
    [void](CloseHist)
}

if (Go) {
    ""
    "[4] Enter → 선택한 파일이 열린다"
    if (-not (Search $Q2)) { Tool "$Q2 로 검색하지 못함" }
    elseif ((Cnt) -ne 1) { Tool "$Q2 결과가 $(Cnt) 개 (기대: 1)" }
    else {
        Click 0
        if ([Drv]::SelUia() -ne 1) { Tool "hdrop.hdrkb 줄이 선택되지 않음" }
        else {
            Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
            $ow0 = @(Get-Process OpenWith -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
            [Drv]::Press(0x0D, $false)
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 8000 -and -not (Test-Path -LiteralPath $flag)) { [Drv]::Wait(100) }
            $ms = $sw.ElapsedMilliseconds
            $opened = Test-Path -LiteralPath $flag
            $ow = @(Get-Process OpenWith -ErrorAction SilentlyContinue | Where-Object { $ow0 -notcontains $_.Id })
            if ($ow.Count -gt 0) { $ow | Stop-Process -Force -ErrorAction SilentlyContinue; Tool "Windows 가 '연결 프로그램 선택' 창을 띄움 (연결 등록이 먹지 않음) → 닫았음" }
            else { Mark $opened ("hdrop.hdrkb 선택 → Enter → 파일 열림 {0} ({1}) (기대: 열림)" -f $opened, $(if ($opened) { "약 $ms ms" } else { '8초 동안 안 열림' })) }
            [Drv]::Wait(800)
            [void][Drv]::Fg($hwnd)
        }
    }
}

if (Go) {
    ""
    "[5] Delete → 휴지통 삭제 확인 창 (확인 창은 [취소] 로 닫는다). 2,000건 넘는 전체 선택에서도 된다"
    if (-not (Search $Q1)) { Tool "$Q1 로 검색하지 못함" }
    else {
        Click 1
        $nm = KbNo ([Drv]::SelTexts())
        if ((WaitSel 1) -ne 1 -or $nm -lt 0) { Tool "1개 선택이 되지 않음 (하단 '$([Drv]::FooterText())')" }
        else { DelTry "2번째 줄 1개 선택" 1 ('hdrkb_{0:D4}.txt' -f $nm) }
    }
}
if (Go) {
    Click 0
    [Drv]::Ctrl(0x41)
    if ((WaitSel $NF 5000) -ne $NF) { Tool "Ctrl+A 뒤 선택 $(SelCount) 개 (기대 $NF)" }
    else {
        DelTry ("Ctrl+A ({0:N0}개, 전체 선택)" -f $NF) $NF ''
        if (Go) { Mark ((SelCount) -eq $NF) ("[취소] 뒤 선택 {0:N0}개 그대로 (기대: {1:N0})" -f (SelCount), $NF) }
    }
}

if (Go) {
    ""
    "[6] F2 → 이름 바꾸기 (창이 뜨고 선택한 이름이 들어 있는지 본 뒤 [취소])"
    Unsel
    Click 2
    $nm = KbNo ([Drv]::SelTexts())
    $name = 'hdrkb_{0:D4}.txt' -f $nm
    if ([Drv]::SelUia() -ne 1 -or $nm -lt 0) { Tool "3번째 줄이 선택되지 않음" }
    else {
        [Drv]::Press(0x71, $false)
        $h = [Drv]::WaitInput($pid0, $hwnd, 4000)
        if ($h -eq [IntPtr]::Zero) { Mark $false "F2 → 이름 바꾸기 창이 뜨지 않음 (기대: 뜬다)" }
        else {
            $v = [Drv]::InputValue($h)
            $closed = [Drv]::CancelConfirm($h, $pid0, $hwnd)
            if (-not $closed) { Tool '이름 바꾸기 창을 [취소] 로 닫지 못함 → 직접 [취소] 를 눌러 주세요' }
            else { Mark ($v -eq $name -and (Test-Path -LiteralPath (Join-Path $dir $name))) ("{0} 선택 → F2 → 이름 바꾸기 창 뜸 · 처음 이름 '{1}' → [취소] → 파일 그대로 {2} (기대: '{0}' · True)" -f $name, $v, (Test-Path -LiteralPath (Join-Path $dir $name))) }
        }
        [void][Drv]::Fg($hwnd)
    }
}

if (Go) {
    ""
    "[7] Ctrl+Shift+C → 선택한 모든 경로 복사"
    Unsel
    Click 0
    [Drv]::Ctrl(0x41)
    if ((WaitSel $NF 5000) -ne $NF) { Tool "Ctrl+A 뒤 선택 $(SelCount) 개 (기대 $NF)" }
    else {
        Set-Clipboard -Value $Mark0
        [Drv]::CtrlShift(0x43)
        $l = Lines (Clip)
        $bad = @($l | Where-Object { $_ -notmatch ('^' + [regex]::Escape($dir) + '\\hdrkb_\d{4}\.txt$') }).Count
        $uq = @($l | Sort-Object -Unique).Count
        Mark ($l.Count -eq $NF -and $bad -eq 0 -and $uq -eq $NF) ("Ctrl+A ({0:N0}개) → Ctrl+Shift+C → {1:N0}줄 · 시험 파일 전체 경로가 아닌 줄 {2} · 서로 다른 줄 {3:N0} (기대: {0:N0} · 0 · {0:N0})" -f $NF, $l.Count, $bad, $uq)
    }
}
if (Go) {
    Unsel
    Click 1; CtrlClick 3; CtrlClick 5
    $sel = [Drv]::SelTexts()
    $want = @($sel -split "`n" | ForEach-Object { KbNo $_ } | Where-Object { $_ -ge 0 } | ForEach-Object { Join-Path $dir ('hdrkb_{0:D4}.txt' -f $_) } | Sort-Object)
    if ([Drv]::SelUia() -ne 3 -or $want.Count -ne 3) { Tool "Ctrl 로 3개 선택이 되지 않음 (UIA $([Drv]::SelUia()) · 강조 $(RowsTxt (Lits)))" }
    else {
        Set-Clipboard -Value $Mark0
        [Drv]::CtrlShift(0x43)
        $l = @(Lines (Clip) | Sort-Object)
        Mark (($l -join '|') -eq ($want -join '|')) ("2 · 4 · 6번째 줄 Ctrl 선택 → Ctrl+Shift+C → {0}줄: {1} (기대: 선택한 3개의 전체 경로)" -f $l.Count, ($l -join ' / '))
    }
}

if (Go) {
    ""
    "[8] Ctrl+Shift+N → 파일 이름 복사"
    Unsel
    Click 4
    $nm = KbNo ([Drv]::SelTexts())
    if ([Drv]::SelUia() -ne 1 -or $nm -lt 0) { Tool "5번째 줄이 선택되지 않음" }
    else {
        $name = 'hdrkb_{0:D4}.txt' -f $nm
        Set-Clipboard -Value $Mark0
        [Drv]::CtrlShift(0x4E)
        $c = Clip
        Mark ($c -eq $name) ("{0} 선택 → Ctrl+Shift+N → 클립보드 '{1}' (기대: '{0}')" -f $name, $c)
    }
}
if (Go) {
    CtrlClick 6
    $sel = [Drv]::SelTexts()
    $want = @($sel -split "`n" | ForEach-Object { KbNo $_ } | Where-Object { $_ -ge 0 } | ForEach-Object { 'hdrkb_{0:D4}.txt' -f $_ } | Sort-Object)
    if ([Drv]::SelUia() -ne 2 -or $want.Count -ne 2) { Tool "Ctrl 로 2개 선택이 되지 않음 (UIA $([Drv]::SelUia()))" }
    else {
        Set-Clipboard -Value $Mark0
        [Drv]::CtrlShift(0x4E)
        $l = @(Lines (Clip) | Sort-Object)
        Mark (($l -join '|') -eq ($want -join '|')) ("5 · 7번째 줄 선택 → Ctrl+Shift+N → {0}줄: {1} (기대: 두 이름, 경로 없이)" -f $l.Count, ($l -join ' / '))
    }
}

if (Go) {
    ""
    "[11] Esc 2단계: 검색창에 검색어가 있을 때 → 검색어와 결과 목록이 지워진다"
    Unsel
    [void][Drv]::Fg($hwnd)
    [void][Drv]::FocusSearch()
    [void](CloseHist)
    $f0 = [Drv]::FocusId(); $s0 = [Drv]::GetSearch(); $n0 = [Drv]::ListItems()
    if ($f0 -ne 'SearchBox' -or $s0 -ne $Q1 -or [Drv]::HistoryOpen($pid0, $hwnd)) { Tool "검색창에 초점 · 검색어가 준비되지 않음 (초점 '$f0' · 검색어 '$s0')" }
    else {
        [Drv]::Press(0x1B, $false)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 3000 -and ([Drv]::GetSearch() -or [Drv]::ListItems() -gt 0)) { [Drv]::Wait(30) }
        [Drv]::Wait(400)
        $s1 = [Drv]::GetSearch(); $n1 = [Drv]::ListItems(); $v1 = [Drv]::Vis($hwnd)
        Mark (-not $s1 -and $n1 -eq 0 -and $v1) ("검색어 있음 · 목록 {0}줄 → Esc → 검색어 '{1}' · 목록 {2}줄 · 창 보임 {3} (기대: '' · 0 · True)" -f $n0, $s1, $n1, $v1)
    }
}

if (Go) {
    ""
    "[13] 히스토리 팝업이 떠 있을 때 Esc → 팝업만 닫힌다 (검색창이 비어 있어도 창은 숨지 않는다)"
    [void][Drv]::Fg($hwnd)
    if (-not [Drv]::HistoryOpen($pid0, $hwnd)) { [Drv]::ClickId('SearchBox'); [Drv]::Wait(800) }
    if (-not [Drv]::HistoryOpen($pid0, $hwnd)) { Tool "검색창을 클릭해도 기록 팝업이 뜨지 않음" }
    else {
        $s0 = [Drv]::GetSearch()
        [Drv]::Press(0x1B, $false); [Drv]::Wait(800)
        $op = [Drv]::HistoryOpen($pid0, $hwnd); $v = [Drv]::Vis($hwnd); $s1 = [Drv]::GetSearch(); $fo = [Drv]::FocusId()
        Mark (-not $op -and $v -and $s1 -eq $s0) ("기록 팝업 떠 있음 (검색어 '{0}') → Esc → 팝업 {1} · 창 보임 {2} · 검색어 '{3}' · 초점 '{4}' (기대: 닫힘 · True · 그대로)" -f $s0, $(if ($op) { '그대로' } else { '닫힘' }), $v, $s1, $fo)
    }
}

if (Go) {
    ""
    "[12] Esc 3단계: 검색창이 비어 있을 때 → 창이 트레이로 숨는다"
    [void][Drv]::Fg($hwnd)
    [void][Drv]::FocusSearch()
    [void](CloseHist)
    if ([Drv]::GetSearch() -or [Drv]::FocusId() -ne 'SearchBox' -or [Drv]::HistoryOpen($pid0, $hwnd)) { Tool "빈 검색창에 초점을 두지 못함 (검색어 '$([Drv]::GetSearch())' · 초점 '$([Drv]::FocusId())')" }
    else {
        [Drv]::Press(0x1B, $false)
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.ElapsedMilliseconds -lt 3000 -and [Drv]::Vis($hwnd)) { [Drv]::Wait(50) }
        $hid = -not [Drv]::Vis($hwnd)
        $ms = $sw.ElapsedMilliseconds
        [Drv]::Wait(500)
        $alive = @(Get-Process -Id $pid0 -ErrorAction SilentlyContinue).Count -eq 1
        Mark ($hid -and $alive) ("빈 검색창에서 Esc → 창 숨김 {0} ({1}ms) · 앱은 계속 실행 중 {2} (기대: True · True)" -f $hid, $ms, $alive)
        if (-not [Drv]::Vis($hwnd)) {
            Start-Process -FilePath $exe
            $sw = [Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 8000 -and -not ([Drv]::Vis($hwnd) -and [Drv]::GetForegroundWindow() -eq $hwnd)) { [Drv]::Wait(100) }
            [Drv]::Wait(1000)
            $cnt = @(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count
            if (-not [Drv]::Vis($hwnd)) { Tool "앱을 다시 실행해도 창이 나타나지 않음 → 트레이 아이콘으로 창을 띄워 주세요" }
            else { "    (다시 실행 → 창 보임 · 프로세스 $cnt 개)" }
            [void][Drv]::Fg($hwnd)
            [Drv]::Init($hwnd)
            [void](CloseHist)
        }
    }
}

""
"[정리] 선택 풀기 · 시험 폴더 · 연결 지우기 · 기록에 새로 들어간 줄 지우기 · 검색어 · 클립보드 되돌림"
[void][Drv]::Fg($hwnd)
CloseDlgs
[void](CloseHist)
Unsel
Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $flag -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath 'HKCU:\Software\Classes\.hdrkb' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath 'HKCU:\Software\Classes\hdrkbfile' -Recurse -Force -ErrorAction SilentlyContinue
[Drv]::AssocChanged()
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
if ($null -ne $clip0 -and $clip0 -ne '') { Set-Clipboard -Value $clip0 }
$h9 = Hist
$reg = (Test-Path 'HKCU:\Software\Classes\.hdrkb') -or (Test-Path 'HKCU:\Software\Classes\hdrkbfile')
if (-not $script:histOk) { Tool "설정 파일($cfg)을 읽지 못해 검색 기록 복원을 확인하지 못함" }
else { Mark ((($h9 | Sort-Object) -join '|') -eq (($h0 | Sort-Object) -join '|') -and -not $reg) ("검색 기록이 처음과 같다 ({0}→{1}개) / 정렬 {2} / 시험 폴더 남음 {3} / 연결 남음 {4} / 검색어 '{5}' / 클립보드 {6}" -f $h0.Count, $h9.Count, (GetSort), (Test-Path -LiteralPath $dir), $reg, [Drv]::GetSearch(), $(if ($null -ne $clip0 -and $clip0 -ne '') { '되돌림' } else { '처음에 글자가 없었음' })) }

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 5장 키보드 조작 13개 항목이 모두 기대대로 동작한다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
