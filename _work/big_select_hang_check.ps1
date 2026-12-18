param([int]$Sec = 65)

$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, WindowsBase -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;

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
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsHungAppWindow(IntPtr h);
    [DllImport("user32.dll")] static extern IntPtr SendMessageTimeout(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint f, int dx, int dy, int data, UIntPtr extra);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr extra);

    public static AutomationElement Footer, ListEl;
    public static double ListLeft, ListTop, ListWidth, ListHeight, Scale;

    public static void Init(IntPtr hwnd)
    {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        Scale = GetDpiForWindow(hwnd) / 96.0;
        if (Scale <= 0) Scale = 1;
        var root = AutomationElement.FromHandle(hwnd);
        Footer = Find(root, "FooterText");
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

    public static double ViewSize()
    {
        try { return ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).Current.VerticalViewSize; } catch { return -1; }
    }

    public static bool ScrollTop()
    {
        try { ((ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern)).SetScrollPercent(ScrollPattern.NoScroll, 0); return true; } catch { return false; }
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
        while (sw.ElapsedMilliseconds < 2000 && GetForegroundWindow() != h) Thread.Sleep(30);
        return GetForegroundWindow() == h;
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

    public static void PressCtrl(byte vk)
    {
        Key(0x11, true);
        Key(vk, true); Key(vk, false);
        Key(0x11, false);
    }

    public static void Park()
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.5), (int)(ListTop + ListHeight + 12 * Scale));
        Thread.Sleep(30);
    }

    public static void ClickTop()
    {
        SetCursorPos((int)(ListLeft + ListWidth * 0.35), (int)(ListTop + 12 * Scale));
        Thread.Sleep(30);
        mouse_event(0x0002, 0, 0, 0, UIntPtr.Zero);
        mouse_event(0x0004, 0, 0, 0, UIntPtr.Zero);
        Thread.Sleep(30);
        Park();
    }

    static IntPtr target;
    static Thread pinger;
    static volatile bool running;
    static readonly object gate = new object();
    static long winStart;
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

    public static void ResetWindow()
    {
        lock (gate) { maxMs = 0; hungTicks = 0; pings = 0; winStart = clock.ElapsedMilliseconds; }
    }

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

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" }
}
function Tool([string]$msg) { $script:tool++; Write-Host "  [스크립트 문제] $msg (하단 '$([Drv]::FooterText())')" }

function Count { $v = [Drv]::ViewSize(); if ($v -le 0) { return -1 }; return [long][math]::Round($script:t0 * $script:v0 / $v) }

function ShowRecent {
    foreach ($x in [Watch]::Recent(6)) { Write-Host "      · $x" }
}

function CheckKeep([string]$when, [long]$base) {
    $sel = SelCount
    $lost = $base - $sel
    $r = [Watch]::Removed
    Mark ($lost -ge 0 -and $lost -le $r) ("{0} 선택 개수 {1:N0} (줄어든 수 {2:N0} / 그동안 다른 프로그램이 지우거나 덮어쓴 n 항목 {3:N0}개, 기대: 줄어든 수 ≤ 그 수)" -f $when, $sel, $lost, $r)
    if ($r -gt 0) { ShowRecent }
    Mark ([Drv]::FooterText() -match '선택') ("{0} 하단: '{1}' (기대: 선택 개수 표시)" -f $when, [Drv]::FooterText())
    return $sel
}

function Wait-Refresh([int]$timeoutMs) {
    $vb = [Drv]::ViewSize(); $fb = [Drv]::FooterText()
    $t0 = [Drv]::Now
    while ([Drv]::Now - $t0 -lt $timeoutMs) {
        Start-Sleep -Milliseconds 20
        $v = [Drv]::ViewSize()
        if (($v -gt 0 -and $v -ne $vb) -or [Drv]::FooterText() -ne $fb) { return ([Drv]::Now - $t0) }
    }
    return -1
}

function Hold([string]$what) {
    Mark ([Drv]::Hung -eq 0 -and [Drv]::MaxMs -lt 5000) ("{0} 동안 화면 멈춤 최대 {1:N0}ms / 응답 없음 {2}회 (기대: 5,000ms 미만 / 0회)" -f $what, [Drv]::MaxMs, [Drv]::Hung)
}

$file = 'D:\n새로고침확인1.txt'

">>> 앱에서 n 으로 검색해 두고 선택이 없게 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 $([math]::Ceiling(($Sec + 30) / 60))분)"
">>> 중간에 $file 을 만들었다가 끝에 지운다"
Read-Host "준비됐으면 Enter"
if (Test-Path -LiteralPath $file) { Remove-Item -LiteralPath $file -Force; Start-Sleep -Seconds 3 }
[Drv]::Init($hwnd)
if (-not [Drv]::Footer -or -not [Drv]::ListEl) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }
if (-not [Drv]::Fg($hwnd)) { "앱을 앞으로 가져오지 못함 → 앱을 한 번 클릭한 뒤 다시 실행"; return }
$ft = [Drv]::FooterText()
if ($ft -match '선택') { "선택이 있음 → 앱에서 Esc 로 선택을 풀고 다시 실행"; return }
$script:t0 = Num $ft
$script:v0 = [Drv]::ViewSize()
"전체 결과: {0:N0}개" -f $script:t0
if ($script:t0 -lt 2001 -or $script:v0 -le 0) { "결과가 2,001개 이상이어야 함 → n 으로 검색한 뒤 다시 실행"; return }
"파일 변화 감시: $([Watch]::Start()) (다른 프로그램이 n 항목을 지우거나 덮어쓰면 선택에서 빠지는 것이 정상이라 그 수를 센다)"

[Drv]::StartPing($hwnd)

"[1] 맨 위 클릭 → Shift+End → ${Sec}초 두기"
[void][Drv]::ScrollTop(); Start-Sleep -Milliseconds 500
[Drv]::ClickTop(); Start-Sleep -Milliseconds 600
[Watch]::Reset()
[Drv]::Press(0x23, $true)
$ts = [Drv]::Now
while ([Drv]::Now - $ts -lt 10000 -and (SelCount) -lt (Count)) { Start-Sleep -Milliseconds 20 }
$sel0 = SelCount
if ($sel0 -lt (Count)) { Tool "Shift+End 뒤 선택이 전체가 되지 않음 ($sel0)"; [Drv]::StopPing(); [Watch]::Stop(); return }
"  Shift+End 선택 {0:N0}개 ({1:N0}ms)" -f $sel0, ([Drv]::Now - $ts)
[Drv]::ResetWindow()
$ts = [Drv]::Now
while ([Drv]::Now - $ts -lt $Sec * 1000) {
    Start-Sleep -Seconds 5
    Write-Host ("    {0,3}초 경과 / 화면 멈춤 최대 {1:N0}ms / 선택 {2:N0}개" -f [int](([Drv]::Now - $ts) / 1000), [Drv]::MaxMs, (SelCount))
}
Mark ([Drv]::Hung -eq 0) ("{0}초 동안 응답 없음 {1}회 (기대: 0회, 핑 {2:N0}번)" -f $Sec, [Drv]::Hung, [Drv]::Pings)
Mark ([Drv]::MaxMs -lt 5000) ("{0}초 동안 화면 멈춤 최대 {1:N0}ms (기대: 5,000ms 미만)" -f $Sec, [Drv]::MaxMs)
$sel1 = CheckKeep "${Sec}초 뒤" $sel0

"[2] 그 상태에서 $file 만들기"
[Drv]::ResetWindow()
New-Item -ItemType File -Path $file -Force | Out-Null
$ms = Wait-Refresh 30000
if ($ms -lt 0) { Mark $false '파일 만들기 뒤 30초 안에 목록이 바뀌지 않음' }
else {
    Start-Sleep -Milliseconds 1500
    Mark ($ms -le 5000) ("파일 만들기 → 목록 갱신까지 {0:N0}ms (기대: 5,000ms 이하) / 지금 결과 수 {1:N0}" -f $ms, (Count))
}
Hold '파일 만들기'
$sel2 = CheckKeep '재검색 뒤' $sel0
"  (선택 개수가 늘지 않았다 → 새 항목은 선택되지 않았다)"
Mark ($sel2 -le $sel1) ("재검색 뒤 선택 개수 {0:N0} (기대: {1:N0} 이하, 새 항목 미포함)" -f $sel2, $sel1)

"[3] Ctrl+A → 새 항목도 선택되는가"
[void][Drv]::Fg($hwnd)
[Drv]::PressCtrl(0x41)
$ts = [Drv]::Now
while ([Drv]::Now - $ts -lt 5000 -and (SelCount) -ne (Count)) { Start-Sleep -Milliseconds 20 }
$sa = SelCount
Mark ($sa -eq (Count) -and $sa -gt $sel2) ("Ctrl+A 뒤 선택 개수 {0:N0} (기대: 새 항목 포함 전체 {1:N0}) / {2:N0}ms" -f $sa, (Count), ([Drv]::Now - $ts))

"[정리] 파일 지우기 → 선택 해제"
[Watch]::Reset()
[Drv]::ResetWindow()
Remove-Item -LiteralPath $file -Force
$ms = Wait-Refresh 30000
if ($ms -lt 0) { Mark $false '파일 지우기 뒤 30초 안에 목록이 바뀌지 않음' }
else {
    Start-Sleep -Milliseconds 1500
    Mark ($ms -le 5000) ("파일 지우기 → 목록 갱신까지 {0:N0}ms (기대: 5,000ms 이하)" -f $ms)
}
Hold '파일 지우기'
$sd = SelCount
$lost = $sa - $sd
Mark ($lost -ge 1 -and $lost -le [Watch]::Removed) ("파일 지우기 뒤 선택 개수 {0:N0} (줄어든 수 {1:N0}, 기대: 지운 파일 1개 포함 {2:N0}개 이내)" -f $sd, $lost, [Watch]::Removed)
[Drv]::StopPing()
[Watch]::Stop()
if ([Watch]::Errors -gt 0) { Tool "파일 변화 감시가 놓친 변화가 있음 ($([Watch]::Errors)번)" }
[void][Drv]::Fg($hwnd)
[Drv]::Press(0x1B, $false)

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 대량 선택 뒤 응답 없음이 없고, 1분 뒤 · 재검색 뒤에도 선택이 유지되며(다른 프로그램이 지우거나 덮어쓴 항목만 빠짐), 새 항목은 Ctrl+A 로만 선택된다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
