$p = Get-Process HdrTracer -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $p) { "HdrTracer가 실행 중이 아님 → 앱을 켜고 다시 실행"; return }
if (-not (Get-Command dotnet-trace -ErrorAction SilentlyContinue)) { "dotnet-trace 없음 → 먼저 실행: dotnet tool install -g dotnet-trace"; return }

$trace = Join-Path $env:TEMP 'sh_k.trace'
$json  = Join-Path $PSScriptRoot 'shiftend2.speedscope.json'
Remove-Item $trace -ErrorAction SilentlyContinue
Get-ChildItem $PSScriptRoot -Filter 'shiftend2*.speedscope.json' | Remove-Item -ErrorAction SilentlyContinue

">>> 앱에서 n 검색 → 목록 중간쯤의 행 하나를 클릭해 둔다"
Read-Host "준비됐으면 Enter (기록을 시작한다)"

$proc = Start-Process dotnet-trace -ArgumentList @('collect', '-p', $p.Id, '--duration', '00:00:00:20', '-o', "`"$trace`"") -NoNewWindow -PassThru
$t0 = Get-Date
while (-not (Test-Path $trace) -and ((Get-Date) - $t0).TotalSeconds -lt 10) { Start-Sleep -Milliseconds 100 }
Start-Sleep -Seconds 1
""
"=================================================================="
">>> 지금 Alt+Tab으로 앱에 가서 Shift+End 를 한 번 누른다 (10초 안에)"
">>> 앱의 행은 클릭하지 않는다. 전체 선택이 되면 그대로 기다린다"
"=================================================================="
$proc.WaitForExit()

if (-not (Test-Path $trace)) { "기록 파일이 만들어지지 않음"; return }
""
"변환 중..."
dotnet-trace convert "$trace" --format Speedscope -o "$json" | Out-Null
Remove-Item $trace -ErrorAction SilentlyContinue
$out = Get-ChildItem $PSScriptRoot -Filter 'shiftend2*.speedscope.json' | Sort-Object LastWriteTime | Select-Object -Last 1
if ($out) { "보낼 파일: $($out.FullName)  ($([math]::Round($out.Length / 1MB, 1)) MB)" } else { "변환 실패" }
