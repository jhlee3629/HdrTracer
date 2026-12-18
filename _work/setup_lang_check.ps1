param([string]$Iss = '', [string]$Iscc = '')

$root = 'D:\VSCWorkSpace\HdrTracer_C#'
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

$langKeys = [ordered]@{
    english  = @('Next', 'Install', 'Cancel')
    korean   = @('다음', '설치', '취소')
    german   = @('Weiter', 'Installieren', 'Abbrechen')
    spanish  = @('Siguiente', 'Instalar', 'Cancelar')
    french   = @('Suivant', 'Installer', 'Annuler')
    japanese = @('次へ', 'インストール', 'キャンセル')
    chinesesimplified = @('下一步', '安装', '取消')
}

function OpenWizard([string]$exe, [string]$arg, [string]$label) {
    $before = @(Get-Process -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    $sp = if ($arg) { Start-Process -FilePath $exe -ArgumentList $arg -PassThru } else { Start-Process -FilePath $exe -PassThru }
    $wizard = [IntPtr]::Zero
    $langDlg = $false
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt 30 -and $wizard -eq [IntPtr]::Zero) {
        if (([Win]::Tops('TSelectLanguageForm')).Count -gt 0) { $langDlg = $true }
        $w = @([Win]::Tops('TWizardForm') | Where-Object { $before -notcontains [Win]::Pid($_) })
        if ($w.Count -gt 0) { $wizard = $w[0] }
        Start-Sleep -Milliseconds 100
    }
    $res = @{ Lang = '?'; Title = ''; Texts = @(); LangDlg = $langDlg; Ok = $false }
    if ($wizard -ne [IntPtr]::Zero) {
        Start-Sleep -Milliseconds 800
        $res.Ok = $true
        $res.Title = [Win]::Text($wizard)
        $res.Texts = @([Win]::Children($wizard))
        $best = 0
        foreach ($k in $langKeys.Keys) {
            $n = 0
            foreach ($kw in $langKeys[$k]) { if (@($res.Texts | Where-Object { $_ -like "*$kw*" }).Count -gt 0) { $n++ } }
            if ($n -gt $best) { $best = $n; $res.Lang = $k }
        }
        Stop-Process -Id ([Win]::Pid($wizard)) -Force -ErrorAction SilentlyContinue
    }
    Stop-Process -Id $sp.Id -Force -ErrorAction SilentlyContinue
    Start-Sleep -Milliseconds 500
    return $res
}

if (-not $Iss) { $Iss = Get-ChildItem -LiteralPath $root -Filter 'HdrTracer.iss' -Recurse -Depth 2 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty FullName }
if (-not $Iscc) {
    $cands = @()
    foreach ($rk in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        Get-ItemProperty -Path $rk -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like 'Inno Setup*' -and $_.InstallLocation } | ForEach-Object { $cands += (Join-Path $_.InstallLocation 'ISCC.exe') }
    }
    $c = Get-Command ISCC.exe -ErrorAction SilentlyContinue; if ($c) { $cands += $c.Source }
    foreach ($base in @(${env:ProgramFiles(x86)}, $env:ProgramFiles, "$env:LOCALAPPDATA\Programs", 'C:\', 'D:\')) {
        if ($base -and (Test-Path -LiteralPath $base)) { Get-ChildItem -LiteralPath $base -Directory -Filter 'Inno Setup*' -ErrorAction SilentlyContinue | ForEach-Object { $cands += (Join-Path $_.FullName 'ISCC.exe') } }
    }
    $Iscc = $cands | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $Iscc) {
        "ISCC.exe 를 자동으로 찾지 못함. 찾아본 곳:"
        $cands | Select-Object -Unique | ForEach-Object { "  $_" }
        "→ ISCC.exe 가 있는 경로를 -Iscc 로 준다 (예: -Iscc 'C:\Program Files (x86)\Inno Setup 6\ISCC.exe')"
        return
    }
}
if (-not $Iss -or -not (Test-Path -LiteralPath $Iss)) { "HdrTracer.iss 를 찾지 못함 → -Iss 로 경로를 준다"; return }
if (-not $Iscc -or -not (Test-Path -LiteralPath $Iscc)) { "ISCC.exe 를 찾지 못함 → -Iscc 로 경로를 준다"; return }

$issText = Get-Content -LiteralPath $Iss -Raw -Encoding UTF8
$zhLine = ([regex]::Match($issText, '(?im)^\s*Name:\s*"chinesesimplified"[^\r\n]*')).Value
$zhFile = ([regex]::Match($zhLine, '(?i)MessagesFile:\s*"([^"]+)"')).Groups[1].Value
$isccDir = Split-Path -Parent $Iscc
$zhPath = if ($zhFile -match '^compiler:(.+)$') { Join-Path $isccDir $Matches[1] } elseif ($zhFile) { if ([IO.Path]::IsPathRooted($zhFile)) { $zhFile } else { Join-Path (Split-Path -Parent $Iss) $zhFile } } else { '' }
$isccVer = (Get-Item -LiteralPath $Iscc).VersionInfo.ProductVersion
$out = Join-Path $env:TEMP 'hdr_lang_check'

">>> 설치 스크립트 $Iss"
">>> 컴파일러 $Iscc (Inno Setup $isccVer)"
">>> 이 터미널은 관리자로 열려 있어야 한다"
">>> 실제 설치 파일(Installer 폴더)은 건드리지 않는다. 시험용 설치 파일을 $out 에 만들고 끝나면 지운다"
">>> 설치 화면을 두 번 띄워 언어만 읽고 바로 닫는다 (아무것도 설치하지 않는다). 그동안 마우스 · 키보드를 건드리지 않는다"
Read-Host "준비됐으면 Enter"

""
"[1] 컴파일이 오류 없이 끝난다"
Mark ([bool]$zhLine) ("[Languages] 의 chinesesimplified 줄: {0}" -f $(if ($zhLine) { $zhLine.Trim() } else { '없음' }))
Mark ($zhPath -and (Test-Path -LiteralPath $zhPath)) ("중국어 메시지 파일: {0} {1}" -f $zhPath, $(if ($zhPath -and (Test-Path -LiteralPath $zhPath)) { '있음' } else { '없음' }))
Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $out -Force | Out-Null
Push-Location (Split-Path -Parent $Iss)
$sw = [Diagnostics.Stopwatch]::StartNew()
$log = & $Iscc "/O$out" '/Fhdr_lang_check' $Iss 2>&1 | ForEach-Object { "$_" }
$code = $LASTEXITCODE
Pop-Location
$okMsg = @($log | Where-Object { $_ -match 'Successful compile' })
$warn = @($log | Where-Object { $_ -match '(?i)warning' })
$setup = Join-Path $out 'hdr_lang_check.exe'
Mark ($code -eq 0 -and $okMsg.Count -gt 0 -and (Test-Path -LiteralPath $setup)) ("ISCC 종료 코드 {0} · '{1}' · 시험용 설치 파일 {2} ({3:N1}초)" -f $code, $(if ($okMsg.Count) { $okMsg[0].Trim() } else { 'Successful compile 없음' }), $(if (Test-Path -LiteralPath $setup) { '만들어짐' } else { '없음' }), $sw.Elapsed.TotalSeconds)
if ($warn.Count) { "    경고 $($warn.Count)줄:"; $warn | Select-Object -First 5 | ForEach-Object { "      $_" } }
if ($code -ne 0) { "    컴파일 출력 마지막 줄:"; $log | Select-Object -Last 8 | ForEach-Object { "      $_" } }

if (Test-Path -LiteralPath $setup) {
    ""
    "[2] /LANG=chinesesimplified 로 실행 → 설치 화면이 중국어"
    $r = OpenWizard $setup '/LANG=chinesesimplified' 'zh'
    if (-not $r.Ok) { Tool '30초 안에 설치 화면이 뜨지 않음' }
    else { Mark ($r.Lang -eq 'chinesesimplified' -and -not $r.LangDlg) ("설치 화면 언어: {0} · 제목 '{1}' · 글자: {2} (기대: chinesesimplified)" -f $r.Lang, $r.Title, (($r.Texts | Where-Object { $_.Length -le 20 } | Select-Object -First 4) -join ' · ')) }

    "[3] 한국어 Windows에서 그냥 실행 → 한국어"
    $uiId = [Win]::GetUserDefaultUILanguage()
    $uiCul = [Globalization.CultureInfo]::GetCultureInfo([int]$uiId)
    "    Windows 표시 언어: $($uiCul.Name)"
    if ($uiCul.TwoLetterISOLanguageName -ne 'ko') { Tool "Windows 표시 언어가 한국어가 아니라 이 항목을 확인할 수 없음" }
    else {
        $r = OpenWizard $setup '' 'ko'
        if (-not $r.Ok) { Tool '30초 안에 설치 화면이 뜨지 않음' }
        else { Mark ($r.Lang -eq 'korean' -and -not $r.LangDlg) ("설치 화면 언어: {0} · 언어 선택 창 {1} · 제목 '{2}' · 글자: {3} (기대: korean · 안 뜸)" -f $r.Lang, $(if ($r.LangDlg) { '떴음' } else { '안 뜸' }), $r.Title, (($r.Texts | Where-Object { $_.Length -le 20 } | Select-Object -First 4) -join ' · ')) }
    }
}

""
"[정리] 시험용 설치 파일 지우기"
Start-Sleep -Seconds 1
Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
"  $out $(if (Test-Path -LiteralPath $out) { '남음 (잠시 뒤 직접 지운다)' } else { '지움' })"

""
if ($script:tool -gt 0) { "판정 보류: 스크립트 문제 $($script:tool)곳 - 이 출력을 보내 주세요" }
elseif ($script:fail -eq 0) { "판정: 정상 - 컴파일이 오류 없이 끝나고, /LANG=chinesesimplified 는 중국어, 그냥 실행하면 한국어로 뜬다" }
else { "판정: 실패 $($script:fail)곳 - 이 출력을 보내 주세요" }
