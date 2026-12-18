$root = 'D:\VSCWorkSpace\HdrTracer_C#'
$proj = Get-ChildItem -Path $root -Recurse -Filter 'HdrTracer.csproj' -File |
    Where-Object { $_.FullName -notmatch '\\(bin|obj|_work)\\' } | Select-Object -First 1
if (-not $proj) { Write-Host "HdrTracer.csproj 를 찾지 못함" -ForegroundColor Red; exit 1 }

$path = $proj.FullName
$bytes = [IO.File]::ReadAllBytes($path)
$bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
$text = [Text.Encoding]::UTF8.GetString($bytes, $(if ($bom) { 3 } else { 0 }), $bytes.Length - $(if ($bom) { 3 } else { 0 }))

if ($text -match '<TieredCompilation>') {
    Write-Host "이미 있음: $([regex]::Match($text, '<TieredCompilation>[^<]*</TieredCompilation>').Value)  ($path)" -ForegroundColor Yellow
    exit 0
}

$nl = if ($text -match "`r`n") { "`r`n" } else { "`n" }
$idx = $text.IndexOf('</PropertyGroup>')
if ($idx -lt 0) { Write-Host "</PropertyGroup> 를 찾지 못함" -ForegroundColor Red; exit 1 }
$lineStart = $text.LastIndexOf("`n", $idx) + 1
$text = $text.Insert($lineStart, "    <TieredCompilation>false</TieredCompilation>$nl")

$enc = New-Object Text.UTF8Encoding($bom)
[IO.File]::WriteAllText($path, $text, $enc)
Write-Host "추가 완료: <TieredCompilation>false</TieredCompilation>  ($path)" -ForegroundColor Green
