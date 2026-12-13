# pack.ps1 - merakit PAKET SEBAR yang bersih dari dist\TalkCraft (hasil build.ps1).
# Prinsip: paket = MESIN saja. Model (LLM, suara RVC) adalah DATA milik pengguna: tidak ikut, diimpor dari luar.
# Ikut: runtime, app, models\rvc (embedder), models\tts (piper), tools\ (alat impor .pth -> ONNX; default IKUT supaya offline penuh).
# Tidak ikut: data\ (log, profil Edge, settings), models\llm, models\voices (kecuali kamu minta lewat -Llms / -IncludeVoices).
# Hasilnya folder siap-unzip + (opsional) .zip + SHA256SUMS.txt.
#
# Pakai (dari folder paket ini):
#   powershell -ExecutionPolicy Bypass -File .\build\pack.ps1
#   powershell -ExecutionPolicy Bypass -File .\build\pack.ps1 -Zip                  # mesin + tools, tanpa model
#   powershell -ExecutionPolicy Bypass -File .\build\pack.ps1 -NoTools -Zip         # tanpa alat impor suara (-~0,7 GB)
#   powershell -ExecutionPolicy Bypass -File .\build\pack.ps1 -Llms e4b_a.Q4_K_M   # (opsional) bundel satu model LLM
#
# -Src            folder hasil build (default dist\TalkCraft)
# -Dest           folder paket (default dist\TalkCraft-paket)
# -Llms           (opsional) nama folder di models\llm yang ikut dibundel (pisah koma). Kosong = TIDAK ADA model LLM.
# -NoTools        buang tools\ (alat impor suara). Default: tools\ ikut.
# -IncludeVoices  sertakan model suara RVC. HANYA kalau kamu punya hak/izin atas suaranya.
# -Zip            buat juga .zip (pakai 7z kalau ada, kalau tidak tar.exe bawaan Windows)
# -NoHash         lewati SHA256SUMS.txt (hashing GGUF besar memakan waktu)
# -Version        teks versi di berkas VERSION (default tanggal)

param(
    [string]$Src = "",
    [string]$Dest = "",
    [string[]]$Llms = @(),
    [switch]$NoTools,
    [switch]$IncludeVoices,
    [switch]$Zip,
    [switch]$NoHash,
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"
$Pkg = Split-Path $PSScriptRoot -Parent
if (-not $Src) { $Src = Join-Path $Pkg "dist\TalkCraft" }
if (-not $Dest) { $Dest = Join-Path $Pkg "dist\TalkCraft-paket" }
if (-not (Test-Path (Join-Path $Src "start.bat"))) { throw "Hasil build tidak ditemukan di $Src. Jalankan build.ps1 dulu." }
$Src = (Resolve-Path $Src).Path
if (-not $Version) { $Version = "build " + (Get-Date -Format "yyyy-MM-dd HH:mm") }
$Llms = @($Llms | ForEach-Object { $_ -split "," } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

function Size-Of($p) {
    if (-not (Test-Path $p)) { return "-" }
    $s = (Get-ChildItem $p -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s -ge 1GB) { return ("{0:N2} GB" -f ($s / 1GB)) } else { return ("{0:N0} MB" -f ($s / 1MB)) }
}

# ---------- model LLM yang dipilih ----------
$llmRoot = Join-Path $Src "models\llm"
$allLlm = @(Get-ChildItem $llmRoot -Directory -ErrorAction SilentlyContinue)
if ($Llms.Count -gt 0) {
    $missing = $Llms | Where-Object { $_ -notin $allLlm.Name }
    if ($missing) { throw "Model tidak ada di models\llm: $($missing -join ', '). Yang ada: $($allLlm.Name -join ', ')" }
    $keep = @($allLlm | Where-Object { $_.Name -in $Llms })
} else { $keep = @() }

# ---------- salin ----------
if (Test-Path $Dest) { Remove-Item $Dest -Recurse -Force }
New-Item -ItemType Directory -Force -Path $Dest | Out-Null
$xd = @("__pycache__", (Join-Path $Src "data"))
if ($NoTools) { $xd += (Join-Path $Src "tools") }
if (-not $IncludeVoices) { $xd += (Join-Path $Src "models\voices") }
$xd += @($allLlm | Where-Object { $_.Name -notin $keep.Name } | ForEach-Object { $_.FullName })
Write-Host "Menyalin ke $Dest ..."
$xf = @("*.pyc", "*.part", "*.tmp")
if ($keep.Count -eq 0) { $xf += "*.gguf" }          # tanpa model LLM: juga buang .gguf lepas
& robocopy $Src $Dest /E /XD @xd /XF @xf /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy gagal ($LASTEXITCODE)" }
$global:LASTEXITCODE = 0

# ---------- segarkan kode aplikasi + bahasa dari folder proyek ----------
# Kode (app\*.py, app\web) dan lang\ selalu diambil dari proyek, jadi paket tidak membawa UI/server lama
# walau build.ps1 belum dijalankan ulang setelah proyek diperbarui. (dist\TalkCraft sendiri diperbarui oleh build.ps1.)
$appDst = Join-Path $Dest "app"
New-Item -ItemType Directory -Force -Path (Join-Path $appDst "web") | Out-Null
Get-ChildItem (Join-Path $Pkg "app") -Filter "*.py" -File | Copy-Item -Destination $appDst -Force
Copy-Item (Join-Path $Pkg "app\web\realtime_input.html") (Join-Path $appDst "web") -Force
foreach ($d in "vrm", "vendor", "bg") { $t = Join-Path $appDst "web\$d"; if (Test-Path $t) { Remove-Item $t -Recurse -Force }; Copy-Item (Join-Path $Pkg "app\web\$d") $t -Recurse -Force }   # avatar VRM + three.js lokal
$langDst = Join-Path $Dest "lang"
New-Item -ItemType Directory -Force -Path $langDst | Out-Null
Get-ChildItem (Join-Path $Pkg "lang") -File | Copy-Item -Destination $langDst -Force

# data\ kosong; models\voices kosong + penjelasan
New-Item -ItemType Directory -Force -Path (Join-Path $Dest "data") | Out-Null
$vd = Join-Path $Dest "models\voices"
New-Item -ItemType Directory -Force -Path $vd | Out-Null
$utf8 = New-Object Text.UTF8Encoding($false)
if (-not $IncludeVoices) {
    [IO.File]::WriteAllText((Join-Path $vd "README.md"), @"
# Model suara (RVC)

Folder ini sengaja kosong. Model suara RVC tidak disertakan (hak/lisensi suara ada pada pemiliknya).

- Cara termudah: tombol **＋ Tambah suara** di aplikasi (pilih berkas ``.pth`` + ``.index``; dikonversi otomatis ke ONNX).
- Manual: taruh folder ``<nama>\voice.onnx`` + ``meta.json`` (+ ``index.npy``) di sini, lalu tekan tombol refresh.
- Model di drive lain: tombol **📁** di aplikasi memilih folder mana pun.
"@, $utf8)
}
$ld = Join-Path $Dest "models\llm"
New-Item -ItemType Directory -Force -Path $ld | Out-Null
if ($keep.Count -eq 0) {
    [IO.File]::WriteAllText((Join-Path $ld "README.md"), @"
# Model LLM

Folder ini sengaja kosong. Model LLM tidak dibundel; kamu bebas memakai model sendiri (format GGUF).

- Buat folder ``<nama>\`` berisi ``model.gguf`` (+ ``mmproj.gguf`` bila mau input audio/gambar), atau taruh ``.gguf`` lepas di sini.
- Pilih modelnya dari dropdown di aplikasi.
- Model di drive lain: tombol **📁** di aplikasi memilih folder mana pun.
"@, $utf8)
}
$td = Join-Path $Dest "models\tts"
New-Item -ItemType Directory -Force -Path $td | Out-Null
[IO.File]::WriteAllText((Join-Path $td "README.md"), @"
# TTS dasar (Piper)

Suara dasar yang kemudian diubah RVC. Bahasa ditentukan model Piper yang dipakai, jadi bebas bahasa apa pun.

- Setiap model = 2 berkas: ``<nama>.onnx`` + ``<nama>.onnx.json`` (mis. ``en_US-lessac-medium.onnx`` dan ``.onnx.json``-nya).
- Daftar model Piper (banyak bahasa): https://huggingface.co/rhasspy/piper-voices
- Taruh di folder ini lalu tekan tombol refresh, atau pakai tombol **📁** di aplikasi untuk memilih folder lain.
- Pilih dari dropdown TTS di kartu Suara keluar.
"@, $utf8)

# config: tanpa pilihan/jalur pribadi
$cfgPath = Join-Path $Dest "config.json"
if (Test-Path $cfgPath) {
    $cfg = Get-Content $cfgPath -Raw | ConvertFrom-Json
    $first = $(if ($keep) { $keep[0].Name } else { "" })
    $cfg.llm | Add-Member -NotePropertyName default_model -NotePropertyValue $first -Force
    $cfg.voice | Add-Member -NotePropertyName default_voice -NotePropertyValue "" -Force
    [IO.File]::WriteAllText($cfgPath, ($cfg | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
}
[IO.File]::WriteAllText((Join-Path $Dest "VERSION"), "TalkCraft $Version`r`n", (New-Object Text.UTF8Encoding($false)))

# ---------- pemeriksaan ----------
$bad = @()
# model suara hanya dicari di models\ dan tools\applio. JANGAN periksa seluruh tools\python: Python sendiri membawa .pth sah (distutils-precedence.pth dll.)
if (-not $IncludeVoices) {
    foreach ($d in (Join-Path $Dest "models"), (Join-Path $Dest "tools\applio")) {
        if (Test-Path $d) { $bad += @(Get-ChildItem $d -Recurse -Include "*.pth", "*.index", "voice.onnx", "index.npy" -File -ErrorAction SilentlyContinue) }
    }
}
if ($keep.Count -eq 0) { $bad += @(Get-ChildItem $Dest -Recurse -Include "*.gguf" -File -ErrorAction SilentlyContinue) }
if (Test-Path (Join-Path $Dest "data\browser")) { $bad += Get-Item (Join-Path $Dest "data\browser") }
if ($bad.Count -gt 0) { throw "Paket tidak bersih, ada: $(($bad | ForEach-Object { $_.FullName }) -join '; ')" }
$must = @("start.bat", "config.json", "runtime\python\python.exe", "runtime\llama\llama-server.exe", "app\launcher.py", "app\server.py",
          "app\llm_manager.py", "app\voice_import.py", "app\rvc_onnx.py", "app\platform_util.py", "app\web\realtime_input.html", "app\web\vrm\vrm-avatar.js", "app\web\vrm\lipsync.js", "app\web\vendor\three.module.min.js", "lang\en.json", "lang\id.json", "models\rvc\contentvec.onnx", "models\rvc\swift.onnx")
if (-not $NoTools) { $must += "tools\python\python.exe", "tools\python\Lib\site-packages\.tools_ok_v3" }   # penanda: alat impor selesai dirakit, bukan setengah jadi
$gone = $must | Where-Object { -not (Test-Path (Join-Path $Dest $_)) }
if ($gone) { throw "Berkas wajib hilang dari paket: $($gone -join ', ')" }

# ---------- checksum ----------
if (-not $NoHash) {
    Write-Host "Menghitung SHA256 (GGUF besar: sabar)..."
    $root = $Dest.TrimEnd("\") + "\"
    $lines = Get-ChildItem $Dest -Recurse -File | Where-Object { $_.Name -ne "SHA256SUMS.txt" } | ForEach-Object {
        "{0}  {1}" -f (Get-FileHash $_.FullName -Algorithm SHA256).Hash.ToLower(), $_.FullName.Substring($root.Length).Replace("\", "/")
    }
    [IO.File]::WriteAllLines((Join-Path $Dest "SHA256SUMS.txt"), $lines, (New-Object Text.UTF8Encoding($false)))
}

# ---------- zip ----------
$zipPath = ""
if ($Zip) {
    $zipPath = "$Dest.zip"
    if (Test-Path $zipPath) { Remove-Item $zipPath -Force }
    $z7 = Get-Command 7z -ErrorAction SilentlyContinue
    if (-not $z7) { foreach ($c in "$env:ProgramFiles\7-Zip\7z.exe", "${env:ProgramFiles(x86)}\7-Zip\7z.exe") { if (Test-Path $c) { $z7 = Get-Item $c; break } } }
    Write-Host "Membuat $zipPath (GGUF/ONNX hampir tidak bisa dikompres, jadi level rendah)..."
    $exe = $(if ($z7) { $(if ($z7.Source) { $z7.Source } else { $z7.FullName }) } else { "" })
    if ($exe) {
        & $exe a -tzip -mx=1 $zipPath (Join-Path $Dest "*") | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "7z gagal ($LASTEXITCODE)" }
    } else {
        & tar.exe -a -c -f $zipPath -C $Dest .
        if ($LASTEXITCODE -ne 0) { throw "tar gagal ($LASTEXITCODE). Pasang 7-Zip lalu ulangi." }
    }
}

Write-Host ""
Write-Host "PAKET SIAP: $Dest ($(Size-Of $Dest))"
Write-Host ("  runtime : " + (Size-Of (Join-Path $Dest "runtime")))
Write-Host ("  models  : " + (Size-Of (Join-Path $Dest "models")))
foreach ($d in @(Get-ChildItem (Join-Path $Dest "models\llm") -Directory -ErrorAction SilentlyContinue)) { Write-Host ("    llm\{0} : {1}" -f $d.Name, (Size-Of $d.FullName)) }
Write-Host ("  app     : " + (Size-Of (Join-Path $Dest "app")))
if (-not $NoTools) { Write-Host ("  tools   : " + (Size-Of (Join-Path $Dest "tools"))) }
if ($zipPath) { Write-Host ("  zip     : {0} ({1:N2} GB)" -f $zipPath, ((Get-Item $zipPath).Length / 1GB)) }
if ($IncludeVoices) { Write-Host "!!! Model suara ikut disertakan. Pastikan kamu berhak membagikannya." -ForegroundColor Yellow }
else { Write-Host "Model suara TIDAK disertakan (pengguna menaruh/menambah sendiri)." }
if ($keep.Count -eq 0) { Write-Host "Model LLM TIDAK disertakan: pengguna mengimpor sendiri (models\llm atau llm.models_dir di config.json)." }
