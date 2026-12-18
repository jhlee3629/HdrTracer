param([string]$Setup = '', [string]$Iss = '', [switch]$IconOnly, [switch]$LaunchOnly)

$root = 'D:\VSCWorkSpace\HdrTracer_C#'
$appId = '{8B5F3A2C-7D14-4E9B-A6F1-2C3D4E5F6A7B}_is1'
$regKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\$appId"

Add-Type -ReferencedAssemblies System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Drawing;
using System.Runtime.InteropServices;
using System.Text;

public static class Win
{
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr p, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("kernel32.dll")] public static extern ushort GetUserDefaultUILanguage();

    public static string Cls(IntPtr h) { var s = new StringBuilder(256); GetClassName(h, s, 256); return s.ToString(); }
    public static string Text(IntPtr h) { var s = new StringBuilder(512); GetWindowText(h, s, 512); return s.ToString(); }
    public static uint Pid(IntPtr h) { uint p; GetWindowThreadProcessId(h, out p); return p; }

    public static List<IntPtr> Tops(string cls)
    {
        var r = new List<IntPtr>();
        EnumWindows((h, l) => { if (IsWindowVisible(h) && Cls(h) == cls) r.Add(h); return true; }, IntPtr.Zero);
        return r;
    }

    public static string[] Children(IntPtr p)
    {
        var r = new List<string>();
        EnumChildWindows(p, (h, l) => { var t = Text(h); if (t.Length > 0 && IsWindowVisible(h)) r.Add(t); return true; }, IntPtr.Zero);
        return r.ToArray();
    }

    static Bitmap Render(Icon i)
    {
        var bm = new Bitmap(32, 32);
        using (var g = Graphics.FromImage(bm)) { g.Clear(Color.Black); g.DrawIcon(i, new Rectangle(0, 0, 32, 32)); }
        return bm;
    }

    static int Diff(Bitmap a, Bitmap b)
    {
        long d = 0;
        for (int y = 0; y < 32; y++)
            for (int x = 0; x < 32; x++)
            {
                var c1 = a.GetPixel(x, y); var c2 = b.GetPixel(x, y);
                d += Math.Abs(c1.R - c2.R) + Math.Abs(c1.G - c2.G) + Math.Abs(c1.B - c2.B);
            }
        return (int)(d / (32 * 32 * 3));
    }

    public static int[] IconDiff(string lnk, string ico, string blank)
    {
        try
        {
            using (var a = Icon.ExtractAssociatedIcon(lnk))
            using (var b = new Icon(ico, 32, 32))
            using (var c = Icon.ExtractAssociatedIcon(blank))
            using (var ba = Render(a))
            using (var bb = Render(b))
            using (var bc = Render(c))
                return new[] { Diff(ba, bb), Diff(ba, bc) };
        }
        catch { return null; }
    }
}
'@

$script:fail = 0
$script:tool = 0
function Mark([bool]$ok, [string]$msg) {
    if ($ok) { Write-Host "  [정상] $msg" } else { $script:fail++; Write-Host "  [실패] $msg" }
}
function Tool([string]$msg) { $script:tool++; Write-Host "  [스크립트 문제] $msg" }
function Consents { return @(Get-Process consent -ErrorAction SilentlyContinue | ForEach-Object { $_.Id }) }
function Lnk([string]$path) {
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    $s = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
    return @{ Target = $s.TargetPath; Icon = $s.IconLocation }
}

function Paths {
    $script:reg = $null
    try { $script:reg = Get-ItemProperty -LiteralPath $regKey -ErrorAction Stop } catch { }
    $script:appDir = if ($reg -and $reg.InstallLocation) { $reg.InstallLocation.TrimEnd('\') } else { 'D:\My App\HdrTracer' }
    $script:exe = Join-Path $appDir 'HdrTracer.exe'
    $script:ico = Join-Path $appDir 'sun.ico'
    $script:exeVer = if (Test-Path -LiteralPath $exe) { (Get-Item -LiteralPath $exe).VersionInfo.ProductVersion } else { '' }
    $script:exeShort = ($exeVer -split '\+')[0]
    $script:tasks = if ($reg) { [string]$reg.'Inno Setup: Selected Tasks' } else { '' }
    $script:group = if ($reg -and $reg.'Inno Setup: Icon Group') { $reg.'Inno Setup: Icon Group' } else { 'HdrTracer' }

    $script:startLnk = Join-Path $env:ProgramData "Microsoft\Windows\Start Menu\Programs\$($script:group)\HdrTracer.lnk"
    $script:deskLnk = Join-Path $env:PUBLIC 'Desktop\HdrTracer.lnk'
}
function IconCheck {
"[6] 바로가기 아이콘 (흰 종이 아님)"
foreach ($pair in @(@('시작 메뉴', $startLnk, (Lnk $startLnk)), @('바탕화면', $deskLnk, (Lnk $deskLnk)))) {
    $nm = $pair[0]; $lp = $pair[1]; $info = $pair[2]
    if (-not $info) { continue }
    $iconFile = ($info.Icon -split ',')[0]
    $okFile = $iconFile -and (Test-Path -LiteralPath $iconFile)
    $blank = Join-Path $env:TEMP 'hdr_icon_blank.hdrnoext'
    [IO.File]::WriteAllText($blank, '')
    $dd = if ($okFile) { [Win]::IconDiff($lp, $iconFile, $blank) } else { $null }
    Remove-Item -LiteralPath $blank -Force -ErrorAction SilentlyContinue
    $dSun = if ($dd) { $dd[0] } else { -1 }; $dBlank = if ($dd) { $dd[1] } else { -1 }
    Mark ($okFile -and $iconFile -ieq $ico -and $dd -and $dSun * 2 -lt $dBlank) ("{0}: 아이콘 파일 '{1}' {2} · Windows가 보여 주는 아이콘과의 차이: sun.ico {3} / 흰 종이 아이콘 {4} (기대: {5} · 있음 · sun.ico 쪽이 흰 종이 쪽의 절반 미만)" -f $nm, $iconFile, $(if ($okFile) { '있음' } else { '없음' }), $dSun, $dBlank, $ico)
}

}

$langKeys = [ordered]@{
    english  = @('Next', 'Install', 'Cancel')
    korean   = @('다음', '설치', '취소')
    german   = @('Weiter', 'Installieren', 'Abbrechen')
    spanish  = @('Siguiente', 'Instalar', 'Cancelar')
    french   = @('Suivant', 'Installer', 'Annuler')
    japanese = @('次へ', 'インストール', 'キャンセル')
    chinesesimplified = @('下一步', '安装', '取消')
}
$cultureToInno = @{ en = 'english'; ko = 'korean'; de = 'german'; es = 'spanish'; fr = 'french'; ja = 'japanese'; zh = 'chinesesimplified' }

if (-not $Setup) { $Setup = Get-ChildItem -LiteralPath (Join-Path $root 'Installer') -Filter 'HdrTracer_Setup_*.exe' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1 -ExpandProperty FullName }
if (-not $Iss) { $Iss = Get-ChildItem -LiteralPath $root -Filter 'HdrTracer.iss' -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName }
if (-not $Setup -or -not (Test-Path -LiteralPath $Setup)) { "설치 파일(HdrTracer_Setup_*.exe)을 찾지 못함 → -Setup 으로 경로를 준다"; return }
if (-not $Iss -or -not (Test-Path -LiteralPath $Iss)) { "HdrTracer.iss 를 찾지 못함 → -Iss 로 경로를 준다"; return }

function WaitExit([int]$sec) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count -gt 0 -and $sw.Elapsed.TotalSeconds -lt $sec) { Start-Sleep -Milliseconds 300 }
    return @(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count -eq 0
}
function Step8 {
    ""
    "[8] 바로가기 더블클릭 → UAC 한 번 → 앱 실행"
    ">>> 앱을 HdrTracer ▼ → 종료 로 끈다"
    Read-Host "껐으면 Enter (탐색기로 시작 메뉴 바로가기를 연다 → UAC 승인)"
    $lnk = Lnk $script:startLnk
    if (-not (WaitExit 30)) { Tool ("앱이 30초가 지나도 꺼지지 않아 [8]을 확인하지 못함 (HdrTracer 프로세스 {0}개, 창 보임 {1}개 — 트레이에 숨긴 것인지 확인)" -f @(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count, @(Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 }).Count) }
    elseif (-not $lnk) { Tool '시작 메뉴 바로가기가 없어 [8]을 확인하지 못함' }
    else {
        $seenC = @{}
        $t1 = Get-Date
        Start-Process explorer.exe -ArgumentList ('"' + $script:startLnk + '"')
        $app = $null
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while ($sw.Elapsed.TotalSeconds -lt 90 -and -not $app) {
            foreach ($c in Consents) { $seenC[$c] = 1 }
            $app = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -ge $t1 -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
            Start-Sleep -Milliseconds 100
        }
        Start-Sleep -Seconds 2
        $n = @(Get-Process HdrTracer -ErrorAction SilentlyContinue).Count
        Mark ($app -and $seenC.Count -eq 1 -and $n -eq 1) ("바로가기 → UAC {0}번 → 앱 창 {1} ({2:N1}초) · 프로세스 {3}개 (기대: UAC 1번 · 뜸 · 1개)" -f $seenC.Count, $(if ($app) { '뜸' } else { '안 뜸' }), $sw.Elapsed.TotalSeconds, $n)
    }
}

if ($IconOnly) { Paths; IconCheck; return }
if ($LaunchOnly) {
    Paths
    ">>> 설치는 하지 않고 [8] 바로가기 실행만 확인한다. 이 터미널은 관리자로 열려 있어야 한다"
    Step8
    ""
    if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
    elseif ($script:fail -eq 0) { "판정: 정상 - 시작 메뉴 바로가기로 UAC 한 번 뒤 앱이 하나 뜬다" }
    else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
    return
}
$issText = Get-Content -LiteralPath $Iss -Raw -Encoding UTF8
function IssValue([string]$key) { $m = [regex]::Match($issText, "(?im)^\s*$key\s*=\s*(.+?)\s*$"); if ($m.Success) { return $m.Groups[1].Value } else { return $null } }
$issVer = ([regex]::Match($issText, '(?im)^#define\s+MyAppVersion\s+"([^"]+)"')).Groups[1].Value
$langSec = [regex]::Match($issText, '(?is)\[Languages\](.*?)(\r?\n\[|$)').Groups[1].Value
$langs = @([regex]::Matches($langSec, '(?im)^\s*Name:\s*"([^"]+)"') | ForEach-Object { $_.Groups[1].Value.ToLower() })
$showDlg = IssValue 'ShowLanguageDialog'
$detect = IssValue 'LanguageDetectionMethod'
$usePrev = IssValue 'UsePreviousLanguage'

$uiId = [Win]::GetUserDefaultUILanguage()
$uiCul = [Globalization.CultureInfo]::GetCultureInfo([int]$uiId)
$uiTwo = $uiCul.TwoLetterISOLanguageName
$fromUi = if ($cultureToInno.ContainsKey($uiTwo) -and $langs -contains $cultureToInno[$uiTwo]) { $cultureToInno[$uiTwo] } else { $langs[0] }
$prevLang = $null
try { $prevLang = (Get-ItemProperty -LiteralPath $regKey -ErrorAction Stop).'Inno Setup: Language' } catch { }
$expectLang = if ($prevLang -and $usePrev -notmatch '^(no|false|0)$' -and $langs -contains $prevLang) { $prevLang } else { $fromUi }

">>> 설치 파일 $Setup"
">>> 설치 스크립트 $Iss (MyAppVersion $issVer)"
">>> 이 터미널은 관리자로 열려 있어야 한다"
""
"[0] 설치 스크립트 설정 (언어)"
"    Windows 표시 언어: $($uiCul.Name) ($($uiCul.DisplayName)) / 설치 스크립트 언어: $($langs -join ', ')"
Mark ($showDlg -match '^(no|false|0)$') ("ShowLanguageDialog = {0} (기대: no → 'Select Setup Language' 창 없음)" -f $(if ($showDlg) { $showDlg } else { '없음(기본 yes)' }))
Mark ((-not $detect) -or $detect -match '^uilanguage$') ("LanguageDetectionMethod = {0} (기대: uilanguage → Windows 표시 언어를 따른다)" -f $(if ($detect) { $detect } else { '없음(기본 uilanguage)' }))
Mark ($langs.Count -gt 0 -and $langs[0] -eq 'english') ("[Languages] 첫 줄 = {0} (기대: english → 목록에 없는 언어의 Windows에서는 영어, 한국어 아님)" -f $(if ($langs.Count) { $langs[0] } else { '없음' }))
"    Inno Setup 규칙: 맞는 언어가 없으면 [Languages] 첫 줄의 언어를 쓴다"
if ($prevLang) { "    이전 설치 언어 '$prevLang' 가 기록돼 있다. UsePreviousLanguage 가 꺼져 있지 않으면 이 언어로 뜬다" }
"    이번에 기대하는 설치 화면 언어: $expectLang"
""
">>> 앱이 켜져 있으면 HdrTracer ▼ → 종료 로 끈다 (트레이에 숨긴 것도 끈다)"
">>> Enter 를 누르면 탐색기로 설치 파일을 연다 → UAC 승인 → 설치 마법사를 끝까지 진행한다"
">>> 바탕화면 바로가기는 원하는 대로 고른다. 마지막 화면에서 '지금 실행' 을 체크한 채 [마침] → UAC 승인"
Read-Host "준비됐으면 Enter"
if (-not (WaitExit 30)) { Tool '앱이 30초가 지나도 꺼지지 않음 → 끄고 다시 실행'; return }

$t0 = Get-Date
$seenC = @{}
$langDlg = $false
$wizard = [IntPtr]::Zero
Start-Process explorer.exe -ArgumentList ('"' + $Setup + '"')
"[1] 설치 마법사가 뜨는가 (UAC 승인을 기다림, 최대 120초)"
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 120 -and $wizard -eq [IntPtr]::Zero) {
    foreach ($c in Consents) { $seenC[$c] = 1 }
    if (([Win]::Tops('TSelectLanguageForm')).Count -gt 0) { $langDlg = $true }
    $w = [Win]::Tops('TWizardForm')
    if ($w.Count -gt 0) { $wizard = $w[0] }
    else {
        $tp = Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.MainWindowHandle -ne 0 -and $_.Path -like '*\is-*\*.tmp' } | Select-Object -First 1
        if ($tp -and [Win]::Cls($tp.MainWindowHandle) -ne 'TSelectLanguageForm' -and [Win]::Children($tp.MainWindowHandle).Count -gt 3) { $wizard = $tp.MainWindowHandle }
    }
    Start-Sleep -Milliseconds 100
}
if ($wizard -eq [IntPtr]::Zero) { Mark $false '설치 마법사가 120초 안에 뜨지 않음'; return }
Start-Sleep -Milliseconds 800
$title = [Win]::Text($wizard)
$texts = [Win]::Children($wizard)
$hit = @{}
foreach ($k in $langKeys.Keys) { $n = 0; foreach ($w in $langKeys[$k]) { if (@($texts | Where-Object { $_ -like "*$w*" }).Count -gt 0) { $n++ } }; $hit[$k] = $n }
$wizLang = ($hit.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1)
$wizLangName = if ($wizLang.Value -gt 0) { $wizLang.Key } else { '?' }
Mark $true ("설치 마법사 뜸: 제목 '{0}' (창 종류 {1}, {2:N1}초, 설치 파일 UAC {3}번)" -f $title, [Win]::Cls($wizard), $sw.Elapsed.TotalSeconds, $seenC.Count)
Mark (-not $langDlg) ("'Select Setup Language' 창: {0} (기대: 안 뜸)" -f $(if ($langDlg) { '떴음' } else { '안 뜸' }))
Mark ($wizLangName -eq $expectLang) ("설치 화면 언어: {0} (버튼 글자: {1}) (기대: {2})" -f $wizLangName, (($texts | Where-Object { $_.Length -le 20 } | Select-Object -First 4) -join ' · '), $expectLang)
$wizPid = [Win]::Pid($wizard)

""
"[2] 설치를 끝까지 진행하고 [마침] 을 누른다 (기다림, 최대 15분)"
$seenC = @{}
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalMinutes -lt 15 -and (Get-Process -Id $wizPid -ErrorAction SilentlyContinue)) {
    foreach ($c in Consents) { $seenC[$c] = 1 }
    Start-Sleep -Milliseconds 100
}
if (Get-Process -Id $wizPid -ErrorAction SilentlyContinue) { Tool '15분 안에 설치가 끝나지 않음'; return }
$tDone = Get-Date

"[3] '지금 실행' → 앱이 에러 없이 뜨는가 (최대 60초, UAC 승인을 기다림)"
$app = $null
$sw = [Diagnostics.Stopwatch]::StartNew()
while ($sw.Elapsed.TotalSeconds -lt 60 -and -not $app) {
    foreach ($c in Consents) { $seenC[$c] = 1 }
    $app = Get-Process HdrTracer -ErrorAction SilentlyContinue | Where-Object { $_.StartTime -ge $t0 -and $_.MainWindowHandle -ne 0 } | Select-Object -First 1
    Start-Sleep -Milliseconds 100
}
$errWins = @([Win]::Tops('#32770') | Where-Object { $p2 = Get-Process -Id ([Win]::Pid($_)) -ErrorAction SilentlyContinue; $p2 -and ($p2.Name -match 'HdrTracer|\.tmp$|Setup') })
if (-not $app) { Mark $false "마침 뒤 60초 안에 앱 창이 뜨지 않음 ('지금 실행' 을 체크하지 않았으면 다시 실행)" }
else {
    Start-Sleep -Seconds 2
    $alive = -not $app.HasExited -and $app.Responding
    Mark ($alive -and $errWins.Count -eq 0) ("앱 뜸: 마침 뒤 {0:N1}초 · 응답 {1} · 오류 창 {2}개 · 마침 뒤 UAC {3}번 (기대: 응답 예 · 오류 창 0 · UAC 1번)" -f (($app.StartTime - $tDone).TotalSeconds), $(if ($alive) { '예' } else { '아니오' }), $errWins.Count, $seenC.Count)
}

Paths
""
"[4] 시작 메뉴 바로가기"
$s = Lnk $startLnk
Mark ($s -and $s.Target -ieq $exe) ("{0}: {1} (대상 '{2}', 기대: 있음 · 대상 {3})" -f $startLnk, $(if ($s) { '있음' } else { '없음' }), $(if ($s) { $s.Target } else { '' }), $exe)

"[5] 바탕화면 바로가기"
$d = Lnk $deskLnk
$wantDesk = $tasks -match 'desktopicon'
Mark ([bool]$d -eq $wantDesk -and (-not $d -or $d.Target -ieq $exe)) ("설치 때 바탕화면 바로가기 선택 {0} → {1}: {2} (기대: {3})" -f $(if ($wantDesk) { '예' } else { '아니오' }), $deskLnk, $(if ($d) { '있음' } else { '없음' }), $(if ($wantDesk) { '있음' } else { '없음' }))

IconCheck
"[7] 제어판 '프로그램 및 기능' 표시 이름"
$dn = if ($reg) { $reg.DisplayName } else { '' }
Mark ($dn -eq "HdrTracer $exeShort") ("표시 이름 '{0}' / 표시 버전 '{1}' / 설치된 exe 버전 '{2}' (기대: 'HdrTracer {3}')" -f $dn, $(if ($reg) { $reg.DisplayVersion } else { '' }), $exeVer, $exeShort)

Step8

""
"[9] 이벤트 뷰어 (설치 이후 HdrTracer 오류 기록)"
$ev = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $t0; Id = 1000, 1002, 1026 } -ErrorAction SilentlyContinue | Where-Object { $_.Message -like '*HdrTracer*' })
Mark ($ev.Count -eq 0) ("설치 뒤 새 오류 기록 {0}건 (기대: 0)" -f $ev.Count)

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 설치 마법사가 Windows 언어로 바로 뜨고, 설치 뒤 앱 · 바로가기 · 아이콘 · 제어판 표시 · 바로가기 실행이 모두 맞다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
