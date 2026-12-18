Add-Type -AssemblyName System.Windows.Forms, UIAutomationClient, UIAutomationTypes
$sig = '[DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr h, int id, uint mod, uint vk); [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr h, int id); [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid); [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extra);'
$HK = Add-Type -MemberDefinition $sig -Name HKCheck2 -Namespace Win32Check -PassThru -ErrorAction SilentlyContinue
if (-not $HK) { $HK = [Win32Check.HKCheck2] }

$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { "HdrTracer가 실행 중이 아님 → 앱을 켜고 다시 실행"; return }

$form = New-Object System.Windows.Forms.Form
$null = $form.Handle
if (-not $HK::RegisterHotKey($form.Handle, 9001, 0x0009, 0x53)) {
    "Win+Alt+S를 잡지 못함 → HdrTracer가 아직 잡고 있다. 설정에서 전역 단축키 끄기 → 확인 후 다시 실행"
    $form.Dispose(); return
}
"[1] Win+Alt+S를 이 터미널이 잡았다"
""
">>> 지금 HdrTracer 설정(Ctrl+,)에서 '전역 단축키' 켜기 → 확인 (60초 안에)"

$A = [System.Windows.Automation.AutomationElement]
$byPid = New-Object System.Windows.Automation.PropertyCondition($A::ProcessIdProperty, $p.Id)
$byId  = New-Object System.Windows.Automation.PropertyCondition($A::AutomationIdProperty, 'FooterText')
$first = $null; $last = $null; $text = $null
$deadline = (Get-Date).AddSeconds(60)
while ((Get-Date) -lt $deadline) {
    $name = $null
    foreach ($w in $A::RootElement.FindAll([System.Windows.Automation.TreeScope]::Children, $byPid)) {
        $ft = $w.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $byId)
        if ($ft) { $name = $ft.Current.Name; break }
    }
    if ($name -and $name -like '*Win+Alt+S*') {
        if (-not $first) { $first = Get-Date; $text = $name; "[2] 하단 문구 나타남: $name" }
        $last = Get-Date
    }
    elseif ($first) { break }
    Start-Sleep -Milliseconds 250
}

if (-not $first) {
    "판정: 실패 - 60초 동안 하단에 등록 실패 문구가 나타나지 않음"
} else {
    $sec = [math]::Round(($last - $first).TotalSeconds, 1)
    "[3] 문구 유지 시간: 약 $sec 초"
    if ($sec -ge 6.5 -and $sec -le 9.5) { "판정: 통과 - 등록 실패 문구가 뜨고 약 8초 뒤 원래 표시로 돌아왔다" }
    else { "판정: 확인 필요 - 문구는 떴지만 유지 시간이 8초와 다르다 ($sec 초)" }
}

""
"[4] Win+Alt+S를 계속 잡고 있다. 지금 Win+Alt+S를 눌러 HdrTracer가 뜨지 않는지 눈으로 확인"
Read-Host "확인했으면 Enter → 단축키를 놓는다"
$null = $HK::UnregisterHotKey($form.Handle, 9001)
"[5] Win+Alt+S를 놓았다"
""
">>> HdrTracer 설정(Ctrl+,)을 열어 아무것도 바꾸지 않고 확인 → 이 터미널을 클릭해 앞으로 가져온다"
Read-Host "했으면 Enter (단축키 등록 여부를 확인하고, Win+Alt+S를 대신 눌러 본다)"

if ($HK::RegisterHotKey($form.Handle, 9002, 0x0009, 0x53)) {
    $null = $HK::UnregisterHotKey($form.Handle, 9002)
    "[6] 등록 확인: Win+Alt+S가 비어 있다 → 앱이 단축키를 다시 등록하지 못했다"
    $reg = $false
} else {
    "[6] 등록 확인: Win+Alt+S를 다른 프로그램이 잡고 있다 (앱이 다시 등록한 것으로 본다)"
    $reg = $true
}
$form.Dispose()

$before = $HK::GetForegroundWindow()
[uint32]$bp = 0; $null = $HK::GetWindowThreadProcessId($before, [ref]$bp)
$beforeName = (Get-Process -Id $bp -ErrorAction SilentlyContinue).ProcessName
$HK::keybd_event(0x5B, 0, 0, [UIntPtr]::Zero)
$HK::keybd_event(0x12, 0, 0, [UIntPtr]::Zero)
$HK::keybd_event(0x53, 0, 0, [UIntPtr]::Zero)
$HK::keybd_event(0x53, 0, 2, [UIntPtr]::Zero)
$HK::keybd_event(0x12, 0, 2, [UIntPtr]::Zero)
$HK::keybd_event(0x5B, 0, 2, [UIntPtr]::Zero)
Start-Sleep -Milliseconds 1500
$after = $HK::GetForegroundWindow()
[uint32]$ap = 0; $null = $HK::GetWindowThreadProcessId($after, [ref]$ap)
$afterName = (Get-Process -Id $ap -ErrorAction SilentlyContinue).ProcessName
"[7] Win+Alt+S 누르기 전 맨 앞: $beforeName / 누른 뒤 맨 앞: $afterName"

if ($afterName -eq 'HdrTracer' -and $beforeName -ne 'HdrTracer') { "판정: 통과 - 단축키가 다시 등록되었고 창이 맨 앞으로 왔다" }
elseif ($beforeName -eq 'HdrTracer') { "판정: 확인 불가 - 누르기 전부터 HdrTracer가 맨 앞이었다. 터미널을 클릭한 뒤 다시 실행" }
elseif (-not $reg) { "판정: 실패 - 설정 확인 뒤에도 앱이 단축키를 다시 등록하지 않았다 (이 출력을 보내 주세요)" }
else { "판정: 실패 - 단축키는 등록됐지만 창이 맨 앞으로 오지 않았다 (이 출력을 보내 주세요)" }
