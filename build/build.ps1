# build.ps1 - rakit folder portabel dist\TalkCraft dari instalasi yang SUDAH ada (folder llm\ hasil skrip lama).
# Butuh internet hanya di sini (python embeddable + paket pip). Hasilnya jalan offline.
#
# Pakai (dari folder paket ini):
#   powershell -ExecutionPolicy Bypass -File .\build\build.ps1 -Llm C:\path\ke\llm
#   powershell -ExecutionPolicy Bypass -File .\build\build.ps1 -Llm ..\llm -Gguf ..\llm\e2b_pruned.Q4_K_M.gguf -Cpu
#   powershell -ExecutionPolicy Bypass -File .\build\build.ps1 -Llm ..\llm -Voices ..\voices      # sertakan model suara (lihat catatan lisensi)
#
# -Llm     folder bahan build. Kosong = deps\ (disiapkan setup.bat: llama.cpp\, voice\applio\, voice\venv\, voice\piper\).
#          Bisa juga folder llm\ lama. File .gguf di sana opsional: tanpa .gguf, hasil build tidak membawa model LLM.
# -Gguf    file GGUF yang dipakai (kosong = .gguf terbaru di -Llm yang bukan bf16; tidak ada = tanpa model)
# -Mmproj  file mmproj .gguf (untuk input audio/gambar). Kosong = dicari otomatis di -Llm
#          (yang namanya cocok dengan GGUF, atau mmproj terbaru). Pakai -NoMmproj untuk menonaktifkan.
# -Engine  onnx (default): RVC lewat ONNX Runtime + DirectML (tanpa torch, kecil). torch: Applio + torch seperti Fase 1.
# -ExportPython  python yang punya torch+transformers (+faiss) untuk ekspor ONNX. Default: venv SUARA di -Llm\voice\venv
#          (dibuat setup.bat, torch/transformers cocok dgn Applio). BUKAN -Llm\venv (itu venv pangkas LLM) dan bukan runtime\ di dist.
#          onnx + onnxruntime dipasang OTOMATIS ke venv itu kalau belum ada.
# -Cpu     (hanya -Engine torch) pasang torch CPU-only (jauh lebih kecil; RVC jalan di CPU). Tanpa -Cpu = torch CUDA (cu128), seperti setup_voice.ps1
# -Voices  folder berisi model RVC (.pth/.index): diekspor ke ONNX (onnx) atau disalin (torch) ke models\voices. Jangan disebarkan kalau suaranya bukan milikmu.
#          Kosong (engine onnx) = otomatis cari .pth di <Out>\models\voices dan <Llm>\voice\models, lalu ekspor yang belum punya voice.onnx.
# -NoTools lewati perakitan alat impor suara (tools\, +~1 GB; hanya untuk tombol "Tambah suara" di UI). Pakai untuk paket sebar.
# -SkipTest lewati uji RVC otomatis (build\test_rvc_real.py) di akhir build
# -Ngl     (opsional) patok jumlah layer GPU. Kosong = llama-server auto-fit VRAM (disarankan).
# -Force   timpa config.json di hasil build dan pasang ulang paket

param(
    [string]$Llm = "",
    [string]$Gguf = "",
    [string]$Mmproj = "",
    [switch]$NoMmproj,
    [string]$Voices = "",
    [string]$Out = "",
    [string]$PiperVoice = "id_ID-news_tts-medium",
    [string]$PythonVersion = "3.12.10",
    [int]$Ngl = 0,
    [int]$Ctx = 0,
    [switch]$Cpu,
    [ValidateSet("onnx", "torch")][string]$Engine = "onnx",
    [string]$ExportPython = "",
    [int]$Centers = 20000,
    [switch]$Fp16,
    [switch]$SkipTest,
    [switch]$NoTools,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Pkg = Split-Path $PSScriptRoot -Parent
if (-not $Out) { $Out = Join-Path $Pkg "dist\TalkCraft" }
if (-not $Llm) { $Llm = Join-Path $Pkg "deps" }       # default: bahan dari setup.bat (deps\)
if (-not (Test-Path $Llm)) { throw "Folder bahan build tidak ada: $Llm. Jalankan setup.bat dulu (atau isi -Llm <folder>)." }
$Llm = (Resolve-Path $Llm).Path
$BuildTmp = Join-Path $Pkg "build\_tmp"
$Rt = Join-Path $Out "runtime"
$PyDir = Join-Path $Rt "python"
$Site = Join-Path $PyDir "Lib\site-packages"
$EmbPy = Join-Path $PyDir "python.exe"
$LlamaOut = Join-Path $Rt "llama"
$AppOut = Join-Path $Out "app"
$Models = Join-Path $Out "models"
New-Item -ItemType Directory -Force -Path $BuildTmp, $PyDir, $Site, $LlamaOut, $AppOut, `
    (Join-Path $Models "llm"), (Join-Path $Models "tts"), (Join-Path $Models "voices"), (Join-Path $Models "rvc"), (Join-Path $Out "data") | Out-Null

function Run-Native {
    param([string]$Exe, [string[]]$ArgList)
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) { throw "GAGAL: $Exe (exit code $LASTEXITCODE). Kirim output di atas ke Claude." }
}
function Py-Has {   # true kalau semua modul bisa diimpor (stderr python tidak boleh menghentikan skrip)
    param([string]$Py, [string]$Mods)
    $old = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    & $Py -c "import $Mods" *> $null
    $ok = ($LASTEXITCODE -eq 0)
    $ErrorActionPreference = $old
    return $ok
}
function Size-Of($p) {
    if (-not (Test-Path $p)) { return "-" }
    $s = (Get-ChildItem $p -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s -ge 1GB) { return ("{0:N2} GB" -f ($s / 1GB)) } else { return ("{0:N0} MB" -f ($s / 1MB)) }
}

# ---------- sumber ----------
$ApplioSrc = Join-Path $Llm "voice\applio"
$PiperSrc = Join-Path $Llm "voice\piper"
$LlamaSrc = Get-ChildItem (Join-Path $Llm "llama.cpp") -Recurse -Filter "llama-server.exe" -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not (Test-Path (Join-Path $ApplioSrc "core.py"))) { throw "Applio tidak ada di $ApplioSrc (jalankan setup.bat dulu)." }
if (-not $LlamaSrc) { throw "llama-server.exe tidak ada di $Llm\llama.cpp (jalankan setup.bat dulu)." }
if (-not $Gguf) {
    $g = Get-ChildItem $Llm -Filter "*.gguf" -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch "bf16|mmproj" } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($g) { $Gguf = $g.FullName }
}
if ($Gguf) { $Gguf = (Resolve-Path $Gguf).Path; Write-Host "GGUF: $Gguf" }
else { Write-Host "GGUF: (tidak ada; model LLM diimpor sendiri dari UI atau models\llm)"; $NoMmproj = $true }
if (-not $Mmproj -and -not $NoMmproj) {
    $base = ([IO.Path]::GetFileNameWithoutExtension($Gguf) -split "\.")[0]
    $cands = @(Get-ChildItem $Llm -Filter "*mmproj*.gguf" -File -ErrorAction SilentlyContinue)
    $m = $cands | Where-Object { $_.Name -like "$base*" } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if (-not $m) { $m = $cands | Sort-Object LastWriteTime -Descending | Select-Object -First 1 }
    if ($m) { $Mmproj = $m.FullName }
}
if ($NoMmproj) { $Mmproj = "" }
if ($Mmproj) { $Mmproj = (Resolve-Path $Mmproj).Path; Write-Host "MMPROJ: $Mmproj" } else { Write-Host "MMPROJ: (tidak ada, input audio nonaktif)" }

# ---------- 1) Python embeddable ----------
if ($Force -and (Test-Path $Site)) { Remove-Item $Site -Recurse -Force; New-Item -ItemType Directory -Force -Path $Site | Out-Null }
if (-not (Test-Path $EmbPy)) {
    Write-Host "[1/8] Mengunduh Python $PythonVersion embeddable..."
    $zip = Join-Path $BuildTmp "pyembed.zip"
    Invoke-WebRequest -Uri "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $PyDir -Force
    Remove-Item $zip -Force
} else { Write-Host "[1/8] Python embeddable sudah ada." }
$short = ($PythonVersion -split "\.")[0..1] -join ""
$pth = Join-Path $PyDir "python$short._pth"
# embeddable mengabaikan PYTHONPATH; semua path diatur di sini. 'import site' wajib aktif agar site-packages terbaca.
[IO.File]::WriteAllText($pth, "python$short.zip`r`n.`r`nLib\site-packages`r`nimport site`r`n", (New-Object Text.UTF8Encoding($false)))

# ---------- 2) alat bantu build: uv + venv sementara (tidak ikut paket) ----------
Write-Host "[2/8] Menyiapkan uv..."
$localUv = Join-Path $Llm "bin\uv.exe"
if (Test-Path $localUv) { $env:PATH = (Split-Path $localUv) + ";" + $env:PATH }     # uv dari setup.bat
$uv = Get-Command uv -CommandType Application -ErrorAction SilentlyContinue
if ($uv) { $uvExe = @($uv.Source); $uvArgs = @() }
else {
    $basePy = Join-Path $Llm "venv\Scripts\python.exe"
    if (-not (Test-Path $basePy)) { $basePy = "python" }
    Run-Native $basePy @("-m", "pip", "install", "-q", "-U", "uv")
    $uvExe = @($basePy); $uvArgs = @("-m", "uv")
}
function Uv { param([string[]]$A) Run-Native $uvExe[0] ($uvArgs + $A) }
$BVenv = Join-Path $BuildTmp "venv"
$BPy = Join-Path $BVenv "Scripts\python.exe"
if (-not (Test-Path $BPy)) { Uv @("venv", "--python", $PythonVersion.Substring(0, 4), $BVenv) }

# ---------- 3) dependensi ke site-packages lokal ----------
# Engine onnx tidak butuh torch/CUDA/numba/scipy dll. Kalau sisa build lama (torch, nvidia, onnxruntime-gpu bentrok) terdeteksi,
# site-packages dibuang dan dipasang ulang BERSIH, tanpa perlu -Force.
if ($Engine -eq "onnx" -and (Test-Path $Site)) {
    $stale = @("torch", "torchaudio", "nvidia", "numba", "llvmlite", "librosa", "scipy", "sklearn", "matplotlib", "transformers", "faiss", "gradio") |
        Where-Object { Test-Path (Join-Path $Site $_) }
    if (Test-Path (Join-Path $Site "onnxruntime\capi\onnxruntime_providers_cuda.dll")) { $stale += "onnxruntime-gpu" }
    if ($stale.Count -gt 0) {
        Write-Host "      Sisa build lama terdeteksi di runtime\python ($($stale -join ', ')) -> site-packages dibuang dan dipasang ulang bersih."
        Remove-Item $Site -Recurse -Force
        New-Item -ItemType Directory -Force -Path $Site | Out-Null
    }
}
$marker = Join-Path $Site ".deps_ok_$Engine"
if (-not (Test-Path $marker)) {
    if ($Engine -eq "onnx") {
        Write-Host "[3/8] Memasang dependensi ringan (onnxruntime-directml, numpy, soxr, piper)..."
        # satu onnxruntime saja (varian DirectML sudah termasuk provider CPU); piper tanpa dependensinya
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, "numpy", "soxr", "onnxruntime-directml")
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, "--no-deps", "piper-tts")
    } else {
        Write-Host "[3/8] Memasang dependensi suara torch (besar, sabar)..."
        $req = Join-Path $ApplioSrc "requirements-engine.txt"
        $idx = if ($Cpu) { "https://download.pytorch.org/whl/cpu" } else { "https://download.pytorch.org/whl/cu128" }
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, "-r", $req, "--extra-index-url", $idx, "--index-strategy", "unsafe-best-match")
        # --no-deps: jangan menimpa onnxruntime milik Applio
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, "--no-deps", "piper-tts")
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, "pathvalidate")
    }
    Set-Content $marker "ok"
} else { Write-Host "[3/8] Dependensi ($Engine) sudah terpasang (pakai -Force untuk ulang)." }

# ---------- 4) Applio (apa adanya; dipangkas jadi rvc_lite di Fase 2) ----------
Write-Host "[4/8] Menyalin Applio..."
$ApplioOut = Join-Path $AppOut "applio"
if ($Engine -eq "onnx") { Write-Host "      (engine onnx: Applio tidak disalin ke paket)"; if (Test-Path $ApplioOut) { Remove-Item $ApplioOut -Recurse -Force } }
else {
& robocopy $ApplioSrc $ApplioOut /E /XD ".git" "__pycache__" "logs" /XF "*.pyc" /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy Applio gagal ($LASTEXITCODE)" }
$global:LASTEXITCODE = 0
}

# ---------- 5) llama-server ----------
Write-Host "[5/8] Menyalin llama-server..."
$LDir = $LlamaSrc.DirectoryName
Copy-Item (Join-Path $LDir "llama-server.exe") $LlamaOut -Force
Get-ChildItem $LDir -Filter "*.dll" -File | Copy-Item -Destination $LlamaOut -Force

# ---------- 6) model ----------
Write-Host "[6/8] Menyalin model..."
# Susunan baru: models\llm\<nama>\model.gguf (+ mmproj.gguf). Folder model lain (buatanmu) TIDAK disentuh.
$mName = ""
New-Item -ItemType Directory -Force -Path (Join-Path $Models "llm") | Out-Null
if ($Gguf) {
    $mName = [IO.Path]::GetFileNameWithoutExtension($Gguf)
    $mDir = Join-Path $Models "llm\$mName"
    New-Item -ItemType Directory -Force -Path $mDir | Out-Null
    Copy-Item $Gguf (Join-Path $mDir "model.gguf") -Force
    $mmDst = Join-Path $mDir "mmproj.gguf"
    if ($Mmproj) { Copy-Item $Mmproj $mmDst -Force }
    elseif (Test-Path $mmDst) { Remove-Item $mmDst -Force }
    foreach ($old in "model.gguf", "mmproj.gguf") {          # susunan lama (berkas lepas) -> dimigrasikan
        $op = Join-Path $Models "llm\$old"
        if (Test-Path $op) { Remove-Item $op -Force; Write-Host "      susunan lama dihapus: llm\$old (sekarang di llm\$mName\)" }
    }
} else { Write-Host "      (tanpa model LLM: impor sendiri lewat UI atau taruh di models\llm)" }
$tts = Join-Path $Models "tts"
$onnx = Join-Path $PiperSrc "$PiperVoice.onnx"
if (Test-Path $onnx) {
    Copy-Item $onnx $tts -Force
    if (Test-Path "$onnx.json") { Copy-Item "$onnx.json" $tts -Force }
} elseif (-not (Test-Path (Join-Path $tts "$PiperVoice.onnx"))) {
    Run-Native $EmbPy @("-m", "piper.download_voices", $PiperVoice, "--download-dir", $tts)
}
# ekspor ONNX (hanya engine onnx): pakai python SUARA (torch+transformers cocok dgn Applio), semua otomatis
if ($Engine -eq "onnx") {
    $ExpPy = $ExportPython
    if (-not $ExpPy) { foreach ($c in "voice\venv", "voice\applio\venv") { $t = Join-Path $Llm "$c\Scripts\python.exe"; if (Test-Path $t) { $ExpPy = $t; break } } }
    $RvcOut = Join-Path $Models "rvc"
    $Exp = Join-Path $Pkg "build\export_rvc_onnx.py"
    $ExpFlags = @(); if ($Fp16) { $ExpFlags = @("--fp16") }
    if (-not $ExpPy -or -not (Test-Path $ExpPy)) {
        throw "Python ekspor tidak ketemu (dicari: $Llm\voice\venv). Jalankan setup_voice.ps1 dulu, atau pakai -ExportPython <python.exe>."
    }
    Write-Host "      Python ekspor: $ExpPy"
    if (-not (Py-Has $ExpPy "torch, transformers")) { throw "Python ekspor ($ExpPy) tidak punya torch+transformers. Itu bukan venv suara; pakai -ExportPython <Llm>\voice\venv\Scripts\python.exe" }
    if (-not (Py-Has $ExpPy "onnx, onnxruntime")) {
        Write-Host "      Memasang onnx + onnxruntime ke venv ekspor..."
        Uv @("pip", "install", "--python", $ExpPy, "onnx", "onnxruntime")
    }
    if (-not (Test-Path (Join-Path $RvcOut "contentvec.onnx")) -or -not (Test-Path (Join-Path $RvcOut "swift.onnx")) -or -not (Test-Path (Join-Path $RvcOut "embedder.json")) -or $Force) {
        Write-Host "      Ekspor embedder (contentvec) + swift ke ONNX..."
        Run-Native $ExpPy (@($Exp, "embedder", "--applio", $ApplioSrc, "--out", $RvcOut) + $ExpFlags)
    } else { Write-Host "      Embedder ONNX sudah ada (pakai -Force untuk ekspor ulang)." }
    # sumber suara: -Voices, atau otomatis dari models\voices (.pth sisa build torch) dan <Llm>\voice\models
    $srcDirs = @()
    if ($Voices) { $srcDirs += (Resolve-Path $Voices).Path }
    else { foreach ($d in (Join-Path $Models "voices"), (Join-Path $Llm "voice\models")) { if (Test-Path $d) { $srcDirs += (Resolve-Path $d).Path } } }
    $seen = @{}
    $exported = 0
    foreach ($sd in $srcDirs) {
        foreach ($p in @(Get-ChildItem $sd -Recurse -Filter "*.pth" -File -ErrorAction SilentlyContinue)) {
            $stem = $p.BaseName
            if ($seen[$stem]) { continue }
            $seen[$stem] = $true
            $vo = Join-Path $Models "voices\$stem"
            if ((Test-Path (Join-Path $vo "voice.onnx")) -and -not $Force) { Write-Host "      Suara $stem sudah diekspor (pakai -Force untuk ulang)."; continue }
            $ix = Get-ChildItem $p.DirectoryName -Filter "*.index" -ErrorAction SilentlyContinue | Where-Object { $_.BaseName -like "*$stem*" -or $stem -like "*$($_.BaseName)*" } | Select-Object -First 1
            $a = @($Exp, "voice", "--applio", $ApplioSrc, "--pth", $p.FullName, "--out", $vo, "--centers", $Centers) + $ExpFlags
            if ($ix) { $a += @("--index", $ix.FullName) }
            Write-Host "      Ekspor suara: $stem"
            Run-Native $ExpPy $a
            $exported++
        }
    }
    if ($exported -gt 0) { Write-Host "      PERINGATAN: model suara ikut diekspor. Jangan sebarkan kalau bukan milikmu / tanpa izin pemilik suara." }
} elseif ($Voices) {
    Get-ChildItem (Resolve-Path $Voices).Path -Recurse -Include "*.pth", "*.index" | Copy-Item -Destination (Join-Path $Models "voices") -Force
    Write-Host "      PERINGATAN: model suara ikut tersalin. Jangan sebarkan kalau bukan milikmu / tanpa izin pemilik suara."
}

# ---------- 7) DLL runtime VC++ (app-local) + file aplikasi ----------
Write-Host "[7/8] Menyalin runtime VC++ dan file aplikasi..."
foreach ($d in "msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll") {
    $s = Join-Path $env:SystemRoot "System32\$d"
    if (Test-Path $s) { Copy-Item $s $PyDir -Force; Copy-Item $s $LlamaOut -Force }
}
Get-ChildItem (Join-Path $Pkg "app") -Filter "*.py" -File | Copy-Item -Destination $AppOut -Force   # semua modul app (launcher, server, llm_manager, rvc_onnx, ...)
New-Item -ItemType Directory -Force -Path (Join-Path $AppOut "web") | Out-Null
Copy-Item (Join-Path $Pkg "app\web\realtime_input.html") (Join-Path $AppOut "web") -Force
foreach ($d in "vrm", "vendor", "bg") { $t = Join-Path $AppOut "web\$d"; if (Test-Path $t) { Remove-Item $t -Recurse -Force }; Copy-Item (Join-Path $Pkg "app\web\$d") $t -Recurse -Force }   # avatar VRM + three.js lokal
# bahasa UI: en/id bawaan selalu ditimpa (kunci baru ikut), berkas bahasa tambahan buatan pengguna tidak disentuh
$LangOut = Join-Path $Out "lang"
New-Item -ItemType Directory -Force -Path $LangOut | Out-Null
Get-ChildItem (Join-Path $Pkg "lang") -File -ErrorAction SilentlyContinue | Copy-Item -Destination $LangOut -Force
Copy-Item (Join-Path $Pkg "start.bat") $Out -Force
# ikon + pembuat pintasan desktop
if (Test-Path (Join-Path $Pkg "assets\icon")) { New-Item -ItemType Directory -Force -Path (Join-Path $Out "assets") | Out-Null; Copy-Item (Join-Path $Pkg "assets\icon") (Join-Path $Out "assets") -Recurse -Force }
Copy-Item (Join-Path $Pkg "buat-shortcut.ps1") $Out -Force -ErrorAction SilentlyContinue
$cfgOut = Join-Path $Out "config.json"
if ($Force -or -not (Test-Path $cfgOut)) {
    $cfg = Get-Content (Join-Path $Pkg "config.json") -Raw | ConvertFrom-Json
    $cfg.llm | Add-Member -NotePropertyName default_model -NotePropertyValue $mName -Force
    if ($Ngl -gt 0) { $cfg.llm | Add-Member -NotePropertyName ngl_override -NotePropertyValue $Ngl -Force }
    if ($Ctx -gt 0) { $cfg.llm.ctx = $Ctx }
    $cfg.voice.piper_model = "models/tts/$PiperVoice.onnx"
    $cfg.voice.cpu = [bool]$Cpu
    $cfg.voice.engine = $(if ($Engine -eq "torch") { "torch" } else { "auto" })
    [IO.File]::WriteAllText($cfgOut, ($cfg | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
} else {
    $cfg = Get-Content $cfgOut -Raw | ConvertFrom-Json
    if ($mName) { $cfg.llm | Add-Member -NotePropertyName default_model -NotePropertyValue $mName -Force }
    # kunci baru dari config bawaan ditambahkan kalau belum ada; nilai yang sudah kamu atur TIDAK diubah
    $tpl = Get-Content (Join-Path $Pkg "config.json") -Raw | ConvertFrom-Json
    foreach ($sec in @("llm", "voice")) {
        if (-not $cfg.$sec) { $cfg | Add-Member -NotePropertyName $sec -NotePropertyValue $tpl.$sec -Force; continue }
        foreach ($p in $tpl.$sec.PSObject.Properties) {
            if (-not ($cfg.$sec.PSObject.Properties.Name -contains $p.Name)) {
                $cfg.$sec | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force
                Write-Host ("      config.json: kunci baru {0}.{1} = {2}" -f $sec, $p.Name, ($p.Value | ConvertTo-Json -Compress))
            }
        }
    }
    [IO.File]::WriteAllText($cfgOut, ($cfg | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
    Write-Host "      config.json sudah ada: hanya llm.default_model yang disinkronkan (pakai -Force untuk reset penuh)."
}

# ---------- 8) uji impor ----------
Write-Host "[8/8] Uji impor di Python embeddable..."
if ($Engine -eq "onnx") {
    & $EmbPy -c "import onnxruntime, soxr, numpy, piper; print('onnxruntime', onnxruntime.__version__, onnxruntime.get_available_providers())"
} else {
    & $EmbPy -c "import torch, onnxruntime, soundfile, piper; print('torch', torch.__version__, 'cuda', torch.cuda.is_available()); print('onnxruntime', onnxruntime.__version__)"
}
if ($LASTEXITCODE -ne 0) { Write-Host "PERINGATAN: uji impor gagal. Kirim output di atas ke Claude." }

# ---------- uji RVC asli (engine onnx): model hasil ekspor + onnxruntime di runtime\python ----------
if ($Engine -eq "onnx" -and -not $SkipTest) {
    $hasVoice = @(Get-ChildItem (Join-Path $Models "voices") -Filter "voice.onnx" -Recurse -ErrorAction SilentlyContinue).Count -gt 0
    if ($hasVoice) {
        Write-Host "Uji RVC (build\test_rvc_real.py, lewati dengan -SkipTest)..."
        & $EmbPy (Join-Path $Pkg "build\test_rvc_real.py") --models $Models --app $AppOut
        if ($LASTEXITCODE -ne 0) { Write-Host "PERINGATAN: uji RVC gagal. Kirim output di atas ke Claude." }
    }
}

# ---------- alat impor suara (opsional): tombol "Tambah suara" di UI ----------
if ($Engine -eq "onnx" -and -not $NoTools) {
    Write-Host "Alat impor suara (tools\; lewati dengan -NoTools)..."
    try {
        $mt = @{ Llm = $Llm; Out = $Out; PythonVersion = $PythonVersion }
        if ($Force) { $mt.Force = $true }
        & (Join-Path $PSScriptRoot "make_tools.ps1") @mt
    } catch {
        Write-Host ""
        Write-Host "!!! PERINGATAN: ALAT IMPOR SUARA GAGAL DIRAKIT: $($_.Exception.Message)" -ForegroundColor Yellow
        Write-Host "      Aplikasi utama tetap jalan. Ulangi sendiri: build\make_tools.ps1 -Llm $Llm"
    }
}

Write-Host ""
Write-Host "SELESAI: $Out"
Write-Host ("  runtime\python : " + (Size-Of $PyDir))
Write-Host ("  runtime\llama  : " + (Size-Of $LlamaOut))
Write-Host ("  app            : " + (Size-Of $AppOut))
Write-Host ("  models         : " + (Size-Of $Models))
Write-Host ("    models\rvc    : " + (Size-Of (Join-Path $Models "rvc")))
Write-Host ("    models\voices : " + (Size-Of (Join-Path $Models "voices")))
Write-Host ("  tools          : " + (Size-Of (Join-Path $Out "tools")))
Write-Host ("  TOTAL          : " + (Size-Of $Out))
if ($Engine -eq "onnx" -and -not $NoTools -and -not (Test-Path (Join-Path $Out "tools\python\Lib\site-packages\.tools_ok_v3"))) {
    Write-Host "!!! ALAT IMPOR SUARA TIDAK LENGKAP: tombol 'Tambah suara' belum bisa dipakai. Lihat pesan PERINGATAN di atas." -ForegroundColor Yellow
}
Write-Host ""
if (-not (Get-ChildItem (Join-Path $Models "voices") -Include "voice.onnx", "*.pth" -Recurse -ErrorAction SilentlyContinue)) {
    Write-Host "Belum ada suara. Jalankan build lagi dengan -Voices <folder .pth>, atau pakai build\export_rvc_onnx.py voice ... --out $Models\voices\<nama>"
} else { Write-Host "Jalankan: $Out\start.bat" }
