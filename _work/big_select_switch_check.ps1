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

    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);

    public static double ViewSize()
    {
        try { return ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).Current.VerticalViewSize; } catch { return -1; }
    }

    public static void PressCtrl(byte vk)
    {
        Key(0x11, true);
        Key(vk, true); Key(vk, false);
        Key(0x11, false);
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

    static IntPtr target;
    static Thread pinger;
    static volatile bool running;
    static readonly object gate = new object();
    static long maxMs, hungTicks, pings;
    static Stopwatch clock = Stopwatch.StartNew();

    public static long Now { get { return clock.ElapsedMilliseconds; } }

    public static void StartPing(IntPtr h)
    {
        target = h;
        running = true;
        pinger = new Thread(() =>
        {
            while (running)
            {
                long t0 = clock.ElapsedMilliseconds;
                IntPtr r;
                SendMessageTimeout(target, 0, IntPtr.Zero, IntPtr.Zero, 0, 30000, out r);
                long ms = clock.ElapsedMilliseconds - t0;
                bool hung = IsHungAppWindow(target);
                lock (gate)
                {
                    pings++;
                    if (ms > maxMs) maxMs = ms;
                    if (hung) hungTicks++;
                }
                Thread.Sleep(50);
            }
        });
        pinger.IsBackground = true;
        pinger.Start();
    }

    public static void ResetWindow() { lock (gate) { maxMs = 0; hungTicks = 0; pings = 0; } }
    public static long MaxMs { get { lock (gate) return maxMs; } }
    public static long Hung { get { lock (gate) return hungTicks; } }
    public static long Pings { get { lock (gate) return pings; } }
    public static void StopPing() { running = false; if (pinger != null) pinger.Join(31000); }
}

public static class Watch
{
    static List<System.IO.FileSystemWatcher> ws = new List<System.IO.FileSystemWatcher>();
    static int removed, errors;
    static System.Collections.Concurrent.ConcurrentQueue<string> recent = new System.Collections.Concurrent.ConcurrentQueue<string>();

    static bool M(string rel)
    {
        if (rel == null) return false;
        var n = System.IO.Path.GetFileName(rel);
        return n != null && n.IndexOf("n", StringComparison.OrdinalIgnoreCase) >= 0;
    }

    static void Rem(string path, string why)
    {
        Interlocked.Increment(ref removed);
        if (recent.Count < 200) recent.Enqueue(why + "  " + path);
    }

    public static string Start()
    {
        var names = new List<string>();
        foreach (var d in System.IO.DriveInfo.GetDrives())
        {
            try
            {
                if (d.DriveType != System.IO.DriveType.Fixed || !d.IsReady || d.DriveFormat != "NTFS") continue;
                var w = new System.IO.FileSystemWatcher(d.RootDirectory.FullName);
                w.IncludeSubdirectories = true;
                w.InternalBufferSize = 65536;
                w.NotifyFilter = System.IO.NotifyFilters.FileName | System.IO.NotifyFilters.DirectoryName;
                w.Deleted += (s, e) => { if (M(e.Name)) Rem(e.FullPath, "지움"); };
                w.Renamed += (s, e) =>
                {
                    if (M(e.OldName) && !M(e.Name)) Rem(e.OldFullPath, "이름 바꿈");
                    else if (M(e.Name)) Rem(e.FullPath, "덮어쓰기 가능");
                };
                w.Error += (s, e) => Interlocked.Increment(ref errors);
                w.EnableRaisingEvents = true;
                ws.Add(w);
                names.Add(d.Name.TrimEnd('\\'));
            }
            catch { }
        }
        return string.Join(", ", names);
    }

    public static void Reset()
    {
        Interlocked.Exchange(ref removed, 0);
        string x;
        while (recent.TryDequeue(out x)) { }
    }

    public static int Removed { get { return Volatile.Read(ref removed); } }
    public static int Errors { get { return Volatile.Read(ref errors); } }
    public static string[] Recent(int n)
    {
        var a = recent.ToArray();
        var r = new List<string>();
        for (int i = 0; i < a.Length && i < n; i++) r.Add(a[i]);
        return r.ToArray();
    }

    public static void Stop()
    {
        foreach (var w in ws) { try { w.EnableRaisingEvents = false; w.Dispose(); } catch { } }
        ws.Clear();
    }
}
'@

function Num([string]$t) {
    if (-not $t) { return -1 }
    $m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
    if ($m.Success) { return [int]($m.Value -replace ',', '') } else { return -1 }
}
function SelCount { $t = [Drv]::FooterText(); if (-not $t -or $t -notmatch '선택') { return 0 }; return (Num $t) }
function Count { $v = [Drv]::ViewSize(); if ($v -le 0) { return -1 }; return [long][math]::Round($script:t0 * $script:v0 / $v) }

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

$Limit = 1000

function Hold([string]$what) {
    Mark ([Drv]::Hung -eq 0 -and [Drv]::MaxMs -lt $Limit) ("{0}: 화면 멈춤 최대 {1:N0}ms / 응답 없음 {2}회 (기대: {3:N0}ms 미만 / 0회)" -f $what, [Drv]::MaxMs, [Drv]::Hung, $Limit)
}

function Keep([string]$what) {
    $sel = SelCount
    if ($script:all) {
        $cnt = Count
        Mark ($sel -eq $cnt) ("{0}: 선택 {1:N0}개 (기대: 전체 {2:N0}개 그대로)" -f $what, $sel, $cnt)
    } else {
        $lost = $script:base - $sel
        $r = [Watch]::Removed
        Mark ($sel -gt 0 -and $lost -ge 0 -and $lost -le $r) ("{0}: 선택 {1:N0}개 (줄어든 수 {2:N0} / 그동안 다른 프로그램이 지우거나 덮어쓴 n 항목 {3:N0}개, 기대: 줄어든 수 ≤ 그 수)" -f $what, $sel, $lost, $r)
        if ($lost -gt 0) { foreach ($x in [Watch]::Recent(6)) { Write-Host "      · $x" } }
    }
}

function SwitchBack([string]$what) {
    [Drv]::ResetWindow()
    if (-not [Drv]::Fg($script:otherH)) { Tool '다른 앱 창으로 전환하지 못함'; return }
    $typed = [Drv]::Work(4)
    if (-not [Drv]::Fg($hwnd)) { Tool '앱으로 돌아오지 못함'; return }
    [Drv]::Wait(2000)
    Hold "$what 다른 앱 전환 → 돌아옴 (다른 앱 입력 $typed 회)"
    Keep "$what 돌아온 뒤"
}

function AltTabs([string]$what, [int]$n) {
    [Drv]::ResetWindow()
    $other = 0; $app = 0; $else = 0
    for ($i = 0; $i -lt $n; $i++) {
        [Drv]::AltTab()
        [Drv]::Wait(500)
        $f = [Drv]::GetForegroundWindow()
        if ($f -eq $hwnd) { $app++ } elseif ([Drv]::IsOther($f)) { $other++ } else { $else++ }
    }
    if ([Drv]::GetForegroundWindow() -ne $hwnd) { [void][Drv]::Fg($hwnd) }
    [Drv]::Wait(2000)
    if ($app + $other -lt $n) { Write-Host "    (Alt+Tab $n 번 중 $else 번은 다른 창으로 갔다)" }
    Hold ("{0} Alt+Tab {1}번 (앱 {2} · 다른 앱 {3})" -f $what, $n, $app, $other)
    Keep "$what Alt+Tab 뒤"
}

function FileThenSwitch([string]$what, [string]$path) {
    [Drv]::ResetWindow()
    $vb = [Drv]::ViewSize(); $fb = [Drv]::FooterText()
    New-Item -ItemType File -Path $path -Force | Out-Null
    $ts = [Drv]::Now; $ms = -1
    while ([Drv]::Now - $ts -lt 30000) {
        [Drv]::Wait(20)
        $v = [Drv]::ViewSize()
        if (($v -gt 0 -and $v -ne $vb) -or [Drv]::FooterText() -ne $fb) { $ms = [Drv]::Now - $ts; break }
    }
    if ($ms -lt 0) { Mark $false "$what 파일 만들기 뒤 30초 안에 목록이 바뀌지 않음"; return }
    [Drv]::Wait(1500)
    Mark ($ms -le 5000) ("{0} 파일 만들기 → 목록 갱신 {1:N0}ms (기대: 5,000ms 이하)" -f $what, $ms)
    Hold "$what 파일 만들기 재검색"
    Keep "$what 재검색 뒤"
    SwitchBack "$what 파일 만든 뒤"
}

function DelFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return }
    $vb = [Drv]::ViewSize(); $fb = [Drv]::FooterText()
    Remove-Item -LiteralPath $path -Force
    $ts = [Drv]::Now
    while ([Drv]::Now - $ts -lt 10000) {
        [Drv]::Wait(20)
        $v = [Drv]::ViewSize()
        if (($v -gt 0 -and $v -ne $vb) -or [Drv]::FooterText() -ne $fb) { break }
    }
    [Drv]::Wait(1500)
}

$f1 = 'D:\n새로고침확인1.txt'
$f2 = 'D:\n새로고침확인2.txt'

">>> 앱에서 n 으로 검색해 두고 선택이 없게 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 2분)"
">>> 확인용 '다른 앱' 창이 뜨고 Alt+Tab 이 여러 번 눌린다. $f1 · $f2 를 만들었다가 지운다"
Read-Host "준비됐으면 Enter"
foreach ($x in @($f1, $f2)) { if (Test-Path -LiteralPath $x) { Remove-Item -LiteralPath $x -Force; Start-Sleep -Seconds 3 } }
[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or -not [Drv]::ListEl) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
$ft = [Drv]::FooterText()
if ($ft -match '선택') { "선택이 있음 → 앱에서 Esc 로 선택을 풀고 다시 실행"; return }
$script:t0 = Num $ft
$script:v0 = [Drv]::ViewSize()
"전체 결과: {0:N0}개 / 파일 변화 감시: {1}" -f $script:t0, [Watch]::Start()
if ($script:t0 -lt 2001 -or $script:v0 -le 0) { "결과가 2,001개 이상이어야 함 → n 으로 검색한 뒤 다시 실행"; [Watch]::Stop(); return }
$script:otherH = [Drv]::OpenOther()
[void][Drv]::Fg($hwnd)
[Drv]::StartPing($hwnd)

"[A] 맨 위 클릭 → Shift+End"
[void][Drv]::ScrollTop(); [Drv]::Wait(500)
[Drv]::ClickSlot(0, $false); [Drv]::Wait(600)
[Watch]::Reset()
[Drv]::Press(0x23, $true)
$ts = [Drv]::Now
while ([Drv]::Now - $ts -lt 10000 -and (SelCount) -lt (Count)) { [Drv]::Wait(20) }
$script:base = SelCount
$script:all = $false
if ($script:base -lt (Count)) { Tool "Shift+End 뒤 선택이 전체가 되지 않음 ($($script:base))" }
else {
    "  Shift+End 선택 {0:N0}개" -f $script:base
    "[1] 다른 앱 전환 → 돌아옴"
    SwitchBack '[1]'
    "[2] Alt+Tab 여러 번"
    AltTabs '[2]' 10
    "[3] $f1 만든 뒤 전환했다 돌아옴"
    FileThenSwitch '[3]' $f1
}

"[B] Ctrl+A 상태에서 같은 확인"
[void][Drv]::Fg($hwnd)
DelFile $f1
[Drv]::PressCtrl(0x41)
$ts = [Drv]::Now
while ([Drv]::Now - $ts -lt 5000 -and (SelCount) -ne (Count)) { [Drv]::Wait(20) }
$script:all = $true
if ((SelCount) -ne (Count)) { Tool "Ctrl+A 뒤 선택 $(SelCount)개가 전체 $(Count)개가 아님" }
else {
    "  Ctrl+A 선택 {0:N0}개" -f (SelCount)
    "[4-1] 다른 앱 전환 → 돌아옴"
    SwitchBack '[4-1]'
    "[4-2] Alt+Tab 여러 번"
    AltTabs '[4-2]' 10
    "[4-3] $f2 만든 뒤 전환했다 돌아옴 (Ctrl+A 는 새 항목도 선택)"
    FileThenSwitch '[4-3]' $f2
}

"[정리] 파일 지우기 → 선택 해제 → 확인용 창 닫기"
[void][Drv]::Fg($hwnd)
DelFile $f1
DelFile $f2
[Drv]::StopPing()
[Watch]::Stop()
if ([Watch]::Errors -gt 0) { Tool "파일 변화 감시가 놓친 변화가 있음 ($([Watch]::Errors)번)" }
[Drv]::CloseOther()
[void][Drv]::Fg($hwnd)
[Drv]::Press(0x1B, $false)

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - Shift+End · Ctrl+A 상태 모두, 전환 · Alt+Tab · 파일 생성 뒤 전환에서 선택이 남고 멈추지 않는다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
