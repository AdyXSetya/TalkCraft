# Fase 0 - ukur dist\TalkCraft (hanya membaca, tidak mengubah apa pun)
#   powershell -ExecutionPolicy Bypass -File .\build\measure.ps1
#   tambah -Net saat aplikasi SEDANG berjalan: cek koneksi keluar (harus kosong = offline)
# Hasil juga disimpan ke dist\TalkCraft\data\logs\measure.txt
param(
    [string]$Dist = (Join-Path $PSScriptRoot "..\dist\TalkCraft"),
    [int]$Top = 25,
    [switch]$Net
)
$ErrorActionPreference = "Continue"
if (-not (Test-Path $Dist)) { throw "Folder tidak ada: $Dist" }
$Dist = (Resolve-Path $Dist).Path
$LogDir = Join-Path $Dist "data\logs"
New-Item -ItemType Directory -Force -Path $LogDir | Out-Null
$null = Start-Transcript -Path (Join-Path $LogDir "measure.txt") -Force

function Size-Of($p) {
    if (-not (Test-Path $p)) { return 0 }
    $s = (Get-ChildItem $p -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s) { return [double]$s } else { return 0 }
}
function MB($b) { "{0,10:N1} MB" -f ($b / 1MB) }

Write-Host "=== TOTAL ==="
Write-Host ("{0}  {1}" -f (MB (Size-Of $Dist)), $Dist)

Write-Host "`n=== PER FOLDER (level 1 dan 2) ==="
foreach ($d in Get-ChildItem $Dist -Directory | Sort-Object Name) {
    Write-Host ("{0}  {1}" -f (MB (Size-Of $d.FullName)), $d.Name)
    foreach ($c in Get-ChildItem $d.FullName -Directory | Sort-Object Name) {
        Write-Host ("{0}      {1}\{2}" -f (MB (Size-Of $c.FullName)), $d.Name, $c.Name)
    }
}

Write-Host "`n=== $Top FILE TERBESAR ==="
Get-ChildItem $Dist -Recurse -File -Force -ErrorAction SilentlyContinue |
    Sort-Object Length -Descending | Select-Object -First $Top |
    ForEach-Object { Write-Host ("{0}  {1}" -f (MB $_.Length), $_.FullName.Substring($Dist.Length + 1)) }

$Site = Join-Path $Dist "runtime\python\Lib\site-packages"
Write-Host "`n=== $Top PAKET TERBESAR DI site-packages ==="
if (Test-Path $Site) {
    Get-ChildItem $Site -Directory | ForEach-Object { [pscustomobject]@{ N = $_.Name; B = (Size-Of $_.FullName) } } |
        Sort-Object B -Descending | Select-Object -First $Top |
        ForEach-Object { Write-Host ("{0}  {1}" -f (MB $_.B), $_.N) }
} else { Write-Host "(site-packages tidak ditemukan: $Site)" }

Write-Host "`n=== MODEL ==="
Get-ChildItem (Join-Path $Dist "models") -Recurse -File -ErrorAction SilentlyContinue |
    Sort-Object Length -Descending |
    ForEach-Object { Write-Host ("{0}  {1}" -f (MB $_.Length), $_.FullName.Substring($Dist.Length + 1)) }

Write-Host "`n=== CEK SISA-SISA YANG SEHARUSNYA TIDAK ADA (engine onnx) ==="
foreach ($n in "torch", "torchaudio", "librosa", "numba", "llvmlite", "scipy", "faiss", "gradio", "transformers", "matplotlib", "sklearn") {
    $has = (Test-Path (Join-Path $Site $n)) -or (@(Get-ChildItem $Site -Directory -Filter "$n-*" -ErrorAction SilentlyContinue).Count -gt 0)
    Write-Host ("{0,-14} {1}" -f $n, $(if ($has) { "ADA   <-- kandidat dibuang" } else { "tidak ada" }))
}
Write-Host ("app\applio      {0}" -f $(if (Test-Path (Join-Path $Dist "app\applio")) { "ADA   <-- kandidat dibuang" } else { "tidak ada" }))
foreach ($f in "*.pth", "*.index") {
    $x = @(Get-ChildItem (Join-Path $Dist "models") -Recurse -Filter $f -ErrorAction SilentlyContinue)
    if ($x.Count) { Write-Host ("{0,-14} {1} file  <-- sisa jalur torch / HAK SUARA, jangan disebarkan" -f $f, $x.Count) }
}

if ($Net) {
    Write-Host "`n=== KONEKSI KELUAR (aplikasi harus sedang berjalan) ==="
    $names = "python", "llama-server", "msedge"
    $bad = @()
    foreach ($c in Get-NetTCPConnection -ErrorAction SilentlyContinue | Where-Object { $_.State -in "Established", "SynSent" }) {
        $p = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
        if (-not $p -or $names -notcontains $p.ProcessName) { continue }
        if ($p.ProcessName -eq "msedge") { continue }      # Edge punya lalu lintas sendiri; yang dicek python + llama
        if ($c.RemoteAddress -in "127.0.0.1", "::1") { continue }
        $bad += ("{0} -> {1}:{2} ({3})" -f $p.ProcessName, $c.RemoteAddress, $c.RemotePort, $c.State)
    }
    if ($bad.Count) { $bad | ForEach-Object { Write-Host "  $_" }; Write-Host "  <-- ADA koneksi non-lokal" }
    else { Write-Host "  tidak ada koneksi non-lokal dari python / llama-server (OK)" }
}
Write-Host "`nSelesai. Salinan: $LogDir\measure.txt"
$null = Stop-Transcript
