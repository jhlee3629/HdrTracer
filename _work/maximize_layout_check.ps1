$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 } | Select-Object -First 1
if (-not $p) { "HdrTracer 창을 찾지 못함 → 앱을 켜고 창을 띄운 뒤 다시 실행"; return }
$hwnd = $p.MainWindowHandle

Add-Type -ReferencedAssemblies UIAutomationClient, UIAutomationTypes, WindowsBase, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;

public static class Lay
{
    [DllImport("user32.dll")] static extern bool SetProcessDpiAwarenessContext(IntPtr v);
    [DllImport("user32.dll")] static extern uint GetDpiForWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsZoomed(IntPtr h);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void keybd_event(byte vk, byte scan, uint f, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    public static AutomationElement Footer, ListEl;
    public static double ListLeft, ListTop, ListWidth, ListHeight, Scale, WinWidth;
    public static string[] HeaderNames;
    public static double[] HeaderLefts;

    public static void Init(IntPtr hwnd, string[] names)
    {
        try { SetProcessDpiAwarenessContext(new IntPtr(-4)); } catch { }
        if (IsIconic(hwnd)) ShowWindow(hwnd, 9);
        SetForegroundWindow(hwnd);
        Thread.Sleep(300);
        Scale = GetDpiForWindow(hwnd) / 96.0;
        if (Scale <= 0) Scale = 1;
        RECT wr; GetWindowRect(hwnd, out wr); WinWidth = wr.Right - wr.Left;
        var root = AutomationElement.FromHandle(hwnd);
        var found = new Dictionary<string, double>();
        Footer = null; ListEl = null;
        var walker = TreeWalker.RawViewWalker;
        var stack = new Stack<AutomationElement>();
        stack.Push(root);
        int visited = 0;
        while (stack.Count > 0 && visited < 6000)
        {
            var e = stack.Pop(); visited++;
            string aid = "", name = "";
            ControlType ct = null;
            try { aid = e.Current.AutomationId; name = e.Current.Name; ct = e.Current.ControlType; } catch { }
            if (aid == "FooterText") Footer = e;
            if (aid == "ResultsList") { ListEl = e; continue; }
            if (ct == ControlType.List || ct == ControlType.DataGrid || ct == ControlType.Table) continue;
            if (Array.IndexOf(names, name) >= 0 && (ct == ControlType.Text || !found.ContainsKey(name)))
            {
                try { found[name] = e.Current.BoundingRectangle.Left; } catch { }
            }
            var c = walker.GetFirstChild(e);
            while (c != null) { stack.Push(c); c = walker.GetNextSibling(c); }
        }
        if (ListEl != null)
        {
            var r = ListEl.Current.BoundingRectangle;
            ListLeft = r.Left; ListTop = r.Top; ListWidth = r.Width; ListHeight = r.Height;
        }
        var ns = new List<string>(); var ls = new List<double>();
        foreach (var n in names) if (found.ContainsKey(n)) { ns.Add(n); ls.Add(found[n]); }
        HeaderNames = ns.ToArray(); HeaderLefts = ls.ToArray();
    }

    public static bool Maximized(IntPtr h) { return IsZoomed(h); }
    public static void Show(IntPtr h, int cmd) { ShowWindow(h, cmd); }

    public static void Esc()
    {
        keybd_event(0x1B, 0, 0, UIntPtr.Zero); keybd_event(0x1B, 0, 2, UIntPtr.Zero);
    }

    public static string FooterText() { try { return Footer == null ? null : Footer.Current.Name; } catch { return null; } }

    public static bool ScrollTo(double percent)
    {
        try { var sp = (ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern); sp.SetScrollPercent(ScrollPattern.NoScroll, percent); return true; }
        catch { return false; }
    }

    public static double TopRow(int total)
    {
        try
        {
            var sp = (ScrollPattern)ListEl.GetCurrentPattern(ScrollPattern.Pattern);
            double pct = sp.Current.VerticalScrollPercent, view = sp.Current.VerticalViewSize;
            return pct / 100.0 * total * (1 - view / 100.0);
        }
        catch { return -1; }
    }

    public static void MouseAway()
    {
        SetCursorPos((int)(ListLeft + 10), (int)(ListTop + ListHeight + 30 * Scale));
        Thread.Sleep(300);
    }

    public static int[] InkLefts()
    {
        int n = HeaderLefts.Length;
        var res = new int[n];
        int x0 = (int)ListLeft, w = (int)ListWidth, y0 = (int)(ListTop + 2 * Scale), h = (int)(24 * Scale * 5);
        using (var bmp = new Bitmap(w, h, PixelFormat.Format32bppArgb))
        {
            using (var g = Graphics.FromImage(bmp)) g.CopyFromScreen(x0, y0, 0, 0, new Size(w, h));
            var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            int stride = data.Stride;
            var buf = new byte[stride * h];
            Marshal.Copy(data.Scan0, buf, 0, buf.Length);
            bmp.UnlockBits(data);
            int pad = (int)(12 * Scale);
            for (int k = 0; k < n; k++)
            {
                int bs = (int)HeaderLefts[k] - x0 - pad;
                int be = k + 1 < n ? (int)HeaderLefts[k + 1] - x0 - pad : w - (int)(14 * Scale);
                if (bs < 0) bs = 0;
                if (be > w) be = w;
                int best = -1;
                for (int y = 0; y < h; y++)
                {
                    int row = y * stride;
                    for (int x = bs; x < be; x++)
                    {
                        int i = row + x * 4;
                        double lum = 0.114 * buf[i] + 0.587 * buf[i + 1] + 0.299 * buf[i + 2];
                        if (lum > 100) { if (best < 0 || x < best) best = x; break; }
                    }
                }
                res[k] = best < 0 ? int.MinValue : best + x0;
            }
        }
        return res;
    }
}
'@

$names = @('DRV', '이름', '경로', '크기', '수정 날짜')

function Snap([string]$label, [int]$total) {
    [Lay]::Init($hwnd, $names)
    [Lay]::MouseAway()
    $top = [Lay]::TopRow($total)
    $ink = [Lay]::InkLefts()
    $off = @()
    for ($k = 0; $k -lt [Lay]::HeaderLefts.Length; $k++) {
        if ($ink[$k] -eq [int]::MinValue) { $off += $null } else { $off += [int]($ink[$k] - [Lay]::HeaderLefts[$k]) }
    }
    $hl = ([Lay]::HeaderLefts | ForEach-Object { [int]$_ }) -join ' / '
    $ol = ($off | ForEach-Object { if ($_ -eq $null) { '?' } else { $_ } }) -join ' / '
    Write-Host ("  {0}: 창 너비 {1}px / 맨 위 행 {2:N1} / 머리글 위치 {3} / 행 글자 - 머리글 {4}" -f $label, [Lay]::WinWidth, $top, $hl, $ol)
    return @{ Top = $top; Off = $off; Width = [Lay]::WinWidth; Heads = [Lay]::HeaderNames.Length }
}

">>> 앱에서 n 으로 검색해 둔다. 이 터미널은 관리자로 열려 있어야 한다"
">>> 실행 중에는 마우스 · 키보드를 건드리지 않는다 (약 15초)"
Read-Host "준비됐으면 Enter"
[Lay]::Init($hwnd, $names)
if (-not [Lay]::Footer -or -not [Lay]::ListEl) { "앱의 하단 문구나 결과 목록을 찾지 못함"; return }
if ([Lay]::HeaderNames.Length -lt 4) { "머리글(DRV · 이름 · 경로 · 크기 · 수정 날짜)을 찾지 못함: $([Lay]::HeaderNames -join ', ')"; return }
$wasMax = [Lay]::Maximized($hwnd)
if ($wasMax) { [Lay]::Show($hwnd, 9); Start-Sleep -Milliseconds 1200; [Lay]::Init($hwnd, $names) }

$t = [Lay]::FooterText()
if ($t -match '선택') { "선택된 항목이 있다 → 앱에서 Esc 로 선택을 푼 뒤 다시 실행"; return }
$m = [regex]::Match($t, '\d{1,3}(,\d{3})+|\d+')
$total = if ($m.Success) { [int]($m.Value -replace ',', '') } else { 0 }
if ($total -le 1000) { "전체 결과 개수를 읽지 못했거나 너무 적다 ($t)"; return }
"전체 결과: $('{0:N0}' -f $total)개 / 머리글: $([Lay]::HeaderNames -join ', ')"

[void][Lay]::ScrollTo(30); Start-Sleep -Milliseconds 800
$a = Snap '최대화 전' $total
[Lay]::Show($hwnd, 3); Start-Sleep -Milliseconds 1500
$b = Snap '최대화 뒤' $total
[Lay]::Show($hwnd, 9); Start-Sleep -Milliseconds 1500
$c = Snap '복원 뒤  ' $total
if ($wasMax) { [Lay]::Show($hwnd, 3) }

""
$fail = 0
$okMax = $b.Width -gt $a.Width
if (-not $okMax) { $fail++ }
"[{0}] 최대화로 창이 넓어졌다 ({1} → {2}px)" -f $(if ($okMax) { '정상' } else { '실패' }), $a.Width, $b.Width

foreach ($pair in @(@('최대화 뒤', $b), @('복원 뒤', $c))) {
    $s = $pair[1]
    $okTop = [math]::Abs($s.Top - $a.Top) -le 1.5
    if (-not $okTop) { $fail++ }
    "[{0}] 스크롤 위치: {1} 맨 위 행 {2:N1} (최대화 전 {3:N1})" -f $(if ($okTop) { '정상' } else { '실패' }), $pair[0], $s.Top, $a.Top
    $bad = @()
    for ($k = 0; $k -lt $a.Off.Count; $k++) {
        if ($a.Off[$k] -eq $null -or $s.Off[$k] -eq $null) { $bad += "$([Lay]::HeaderNames[$k])(읽지 못함)"; continue }
        if ([math]::Abs($s.Off[$k] - $a.Off[$k]) -gt 2) { $bad += "$([Lay]::HeaderNames[$k])($($a.Off[$k])→$($s.Off[$k])px)" }
    }
    $okCol = $bad.Count -eq 0
    if (-not $okCol) { $fail++ }
    "[{0}] 열 배치: {1} 행 글자가 머리글과 같은 자리에서 시작한다{2}" -f $(if ($okCol) { '정상' } else { '실패' }), $pair[0], $(if ($okCol) { '' } else { ' - 어긋난 열: ' + ($bad -join ', ') })
}
""
if ($fail -eq 0) { "판정: 정상 - 최대화 · 복원 뒤 열 배치와 스크롤 위치가 그대로다" } else { "판정: 실패 $fail곳 - 이 출력을 보내 주세요" }
