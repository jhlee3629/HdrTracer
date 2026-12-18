param([int]$Runs = 3, [string]$Query = 'n', [int]$FirstDelaySec = 0, [string[]]$DotnetEnv = @())

Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes, System.Windows.Forms
Add-Type -Name Fg -Namespace StartMeasure -MemberDefinition '[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);' -ErrorAction SilentlyContinue
$A  = [System.Windows.Automation.AutomationElement]
$CT = [System.Windows.Automation.ControlType]

$exe = $null
$reg = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{8B5F3A2C-7D14-4E9B-A6F1-2C3D4E5F6A7B}_is1' -ErrorAction SilentlyContinue
if ($reg -and $reg.InstallLocation) { $exe = Join-Path $reg.InstallLocation 'HdrTracer.exe' }
if (-not $exe -or -not (Test-Path $exe)) { $exe = 'D:\My App\HdrTracer\HdrTracer.exe' }
if (-not (Test-Path $exe)) { "설치된 HdrTracer.exe를 찾지 못함"; return }
$ver = (Get-Item $exe).VersionInfo.ProductVersion
$logDir = 'D:\VSCWorkSpace\HdrTracer_C#\_work'
New-Item -ItemType Directory $logDir -Force | Out-Null
$log = Join-Path $logDir 'startup_measure.log'

function Find-ById($root, [string]$id) {
    $walker = [System.Windows.Automation.TreeWalker]::ControlViewWalker
    $queue = New-Object System.Collections.Queue
    $queue.Enqueue($root)
    while ($queue.Count -gt 0) {
        $e = $queue.Dequeue()
        try {
            if ($e.Current.AutomationId -eq $id) { return $e }
            if ($e.Current.ControlType -eq $CT::List) { continue }
            $c = $walker.GetFirstChild($e)
            while ($c) { $queue.Enqueue($c); $c = $walker.GetNextSibling($c) }
        } catch { }
    }
    return $null
}

function Get-Ms([string]$text) {
    $m = [regex]::Match($text, '\(([\d,]+)\s*ms\)')
    if ($m.Success) { return [int]($m.Groups[1].Value -replace ',', '') }
    return $null
}

function Invoke-Search($hwnd, $box, $footer, [string]$q, [int]$timeoutSec) {
    $before = $footer.Current.Name
    [void][StartMeasure.Fg]::SetForegroundWindow($hwnd)
    Start-Sleep -Milliseconds 100
    $box.SetFocus()
    ([System.Windows.Automation.ValuePattern]$box.GetCurrentPattern([System.Windows.Automation.ValuePattern]::Pattern)).SetValue($q)
    Start-Sleep -Milliseconds 150
    $sw = [Diagnostics.Stopwatch]::StartNew()
    [System.Windows.Forms.SendKeys]::SendWait('{ENTER}')
    while ($sw.Elapsed.TotalSeconds -lt $timeoutSec) {
        $now = $footer.Current.Name
        if ($now -ne $before -and (Get-Ms $now) -ne $null) { return @{ Wall = [int]$sw.ElapsedMilliseconds; App = (Get-Ms $now); Text = $now } }
        Start-Sleep -Milliseconds 20
    }
    $now = $footer.Current.Name
    return @{ Wall = $null; App = (Get-Ms $now); Text = $now; Timeout = $true }
}

"HdrTracer 시작 측정  버전 $ver  ($exe)"
foreach ($kv in @('TieredCompilation', 'TieredPGO', 'TC_QuickJitForLoops', 'ReadyToRun')) { Remove-Item "Env:DOTNET_$kv" -ErrorAction SilentlyContinue }
foreach ($kv in $DotnetEnv) { $k, $v = $kv -split '=', 2; Set-Item "Env:DOTNET_$k" $v }
$envText = if ($DotnetEnv.Count) { ($DotnetEnv | ForEach-Object { "DOTNET_$_" }) -join ' ' } else { '없음' }
"검색어: $Query / 반복: $Runs 회 / 첫 검색: 검색 가능 후 $FirstDelaySec 초 뒤 / .NET 실행 설정: $envText"
""
if (Get-Process HdrTracer -ErrorAction SilentlyContinue) {
    ">>> 먼저 앱을 트레이 아이콘 → 종료 로 끄세요 (캐시가 저장되어야 공정한 측정이 됩니다)"
    while (Get-Process HdrTracer -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 500 }
    "    종료 확인"
    Start-Sleep -Seconds 2
}

$rows = @()
for ($run = 1; $run -le $Runs; $run++) {
    if ($run -gt 1) {
        Get-Process HdrTracer -ErrorAction SilentlyContinue | Stop-Process -Force
        while (Get-Process HdrTracer -ErrorAction SilentlyContinue) { Start-Sleep -Milliseconds 200 }
        Start-Sleep -Seconds 3
    }

    $sw = [Diagnostics.Stopwatch]::StartNew()
    $p = Start-Process $exe -PassThru
    $tWindow = $null; $tReady = $null; $box = $null; $footer = $null
    while ($sw.Elapsed.TotalSeconds -lt 120) {
        $p.Refresh()
        if ($p.MainWindowHandle -ne [IntPtr]::Zero) {
            if (-not $tWindow) { $tWindow = $sw.ElapsedMilliseconds }
            try {
                $win = $A::FromHandle($p.MainWindowHandle)
                if (-not $box) { $box = Find-ById $win 'SearchBox' }
                if ($box -and $box.Current.IsEnabled) { $tReady = $sw.ElapsedMilliseconds; break }
            } catch { }
        }
        Start-Sleep -Milliseconds 30
    }
    if (-not $tReady) { "[$run] 120초 안에 검색창이 켜지지 않음 → 중단"; break }

    $footer = Find-ById $A::FromHandle($p.MainWindowHandle) 'FooterText'
    if (-not $footer) { "[$run] 하단 표시줄을 찾지 못함 → 중단"; break }

    if ($FirstDelaySec -gt 0) { Start-Sleep -Seconds $FirstDelaySec }
    $first = Invoke-Search $p.MainWindowHandle $box $footer $Query 60
    Start-Sleep -Seconds 5
    $rep = @(); $repWall = @()
    for ($k = 0; $k -lt 3; $k++) {
        $null = Invoke-Search $p.MainWindowHandle $box $footer 'zqxjv없음7731' 15
        Start-Sleep -Milliseconds 500
        $r = Invoke-Search $p.MainWindowHandle $box $footer $Query 60
        $rep += $r.App
        $repWall += $r.Wall
        Start-Sleep -Seconds 2
    }
    $repSorted = @($rep | Where-Object { $_ -ne $null } | Sort-Object)
    $median = if ($repSorted.Count) { $repSorted[[int][math]::Floor($repSorted.Count / 2)] } else { $null }
    $wallSorted = @($repWall | Where-Object { $_ -ne $null } | Sort-Object)
    $wallMedian = if ($wallSorted.Count) { $wallSorted[[int][math]::Floor($wallSorted.Count / 2)] } else { $null }

    $row = [pscustomobject]@{
        회차          = $run
        창표시_초     = [math]::Round($tWindow / 1000, 2)
        검색가능_초   = [math]::Round($tReady / 1000, 2)
        첫검색_ms     = $first.App
        첫검색_체감ms = $first.Wall
        반복검색_ms   = ($rep -join ' / ')
        반복중앙_ms   = $median
        반복체감_ms   = ($repWall -join ' / ')
        반복체감중앙  = $wallMedian
    }
    $rows += $row
    "[$run] 창 표시 $($row.창표시_초)초 / 검색 가능 $($row.검색가능_초)초 / 첫 검색 $($first.App)ms (체감 $($first.Wall)ms) / 반복 $($row.반복검색_ms)ms (체감 $($row.반복체감_ms)ms)"
    if ($first.Timeout) { "     첫 검색 결과가 제한 시간 안에 하단에 나오지 않음: $($first.Text)" }
}

if ($rows.Count -eq 0) { return }
""
$rows | Format-Table -AutoSize

$readyAvg = [math]::Round((($rows | Measure-Object 검색가능_초 -Average).Average), 2)
$firstAvg = [math]::Round((($rows | Measure-Object 첫검색_ms -Average).Average), 0)
$repAll   = @($rows | ForEach-Object { $_.반복중앙_ms } | Where-Object { $_ -ne $null })
$repAvg   = if ($repAll.Count) { [math]::Round((($repAll | Measure-Object -Average).Average), 0) } else { 0 }
$fwAll    = @($rows | ForEach-Object { $_.첫검색_체감ms } | Where-Object { $_ -ne $null })
$fwAvg    = if ($fwAll.Count) { [math]::Round((($fwAll | Measure-Object -Average).Average), 0) } else { 0 }
$rwAll    = @($rows | ForEach-Object { $_.반복체감중앙 } | Where-Object { $_ -ne $null })
$rwAvg    = if ($rwAll.Count) { [math]::Round((($rwAll | Measure-Object -Average).Average), 0) } else { 0 }

"검색 가능까지 평균 : $readyAvg 초  ← v1.3.7 기준값으로 체크리스트에 적어 두고 다음 버전과 비교"
"켠 직후 첫 검색 평균: $firstAvg ms / 반복 검색 평균: $repAvg ms  (v1.3.5 기준: 첫 검색 370ms, 반복 314~346ms)"
$ok = ($repAvg -gt 0 -and $firstAvg -le [math]::Max($repAvg * 2, $repAvg + 300))
"판정(첫 검색 하단 ms): " + $(if ($ok) { "정상 - 켠 직후 첫 검색이 반복 검색과 비슷하다" } else { "확인 필요 - 켠 직후 첫 검색이 반복 검색보다 크게 느리다" })
"체감 시간 평균     : 켠 직후 첫 검색 $fwAvg ms / 반복 검색 $rwAvg ms  (Enter → 하단 표시가 바뀔 때까지)"
$okWall = ($rwAvg -gt 0 -and $fwAvg -le [math]::Max($rwAvg * 2, $rwAvg + 300))
"판정(체감)        : " + $(if ($okWall) { "정상 - 첫 검색의 체감 시간도 반복 검색과 비슷하다 (켠 직후 기다림 없음)" } else { "확인 필요 - 켠 직후 첫 검색만 체감 시간이 크게 길다 (켠 직후 무언가를 기다림)" })

$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm'
Add-Content $log "[$stamp] 버전 $ver / 검색어 $Query / .NET 설정 $envText / 첫 검색 지연 ${FirstDelaySec}초 / 검색 가능 평균 ${readyAvg}초 / 첫 검색 평균 ${firstAvg}ms / 반복 평균 ${repAvg}ms / 체감 첫 ${fwAvg}ms 반복 ${rwAvg}ms"
foreach ($r in $rows) { Add-Content $log ("    " + (($r.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) -join ' ')) }
""
foreach ($kv in $DotnetEnv) { $k = ($kv -split '=', 2)[0]; Remove-Item "Env:DOTNET_$k" -ErrorAction SilentlyContinue }
"기록 저장: $log"
