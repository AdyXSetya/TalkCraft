# setup.ps1 - menyiapkan SEMUA bahan build di deps\ lalu menjalankan build.ps1. Mandiri: tidak butuh folder llm\ lama.
# Biasanya dijalankan lewat setup.bat (klik dua kali). Butuh internet hanya di sini; hasil build jalan offline.
#
# Yang disiapkan (di folder deps\ milik proyek ini, susunannya sama dengan folder llm\ lama):
#   deps\bin\uv.exe            pengelola paket Python (diunduh; Python sistem TIDAK diperlukan)
#   deps\llama.cpp\            llama-server (rilis resmi llama.cpp; varian dipilih otomatis sesuai GPU, bisa diatur -Llama)
#   deps\voice\applio\         kode Applio (RVC) + model pendukung (contentvec, rmvpe, swift)
#   deps\voice\venv\           Python 3.12 + torch CPU + paket ekspor ONNX (tanpa paket CUDA berukuran GB)
#   deps\voice\piper\          suara Piper (TTS offline)
#
# Pakai:
#   setup.bat                              # siapkan bahan + build
#   setup.bat -Llama cpu                   # paksa llama-server CPU (PC tanpa GPU)
#   setup.bat -Llama vulkan                # AMD / Intel Arc
#   setup.bat -SetupOnly                   # hanya siapkan bahan, tanpa build
#   setup.bat -Gguf C:\model\x.gguf        # (opsional) bundel satu model LLM ke hasil build
#
# -Llama      auto | cuda (CUDA 12.x) | cuda13 | vulkan | rocm | cpu     (auto: NVIDIA->cuda, AMD/Arc->vulkan, lainnya->cpu)
# -LlamaTag   tag rilis llama.cpp (mis. b12931). Kosong = rilis terbaru yang berkas varian-nya lengkap.
# -ApplioRef  cabang/tag/commit Applio (default main). Untuk hasil yang bisa diulang, isi commit yang sudah kamu uji.
# -SetupOnly  berhenti setelah bahan siap
# -Gguf, -Voices, -NoTools, -SkipTest   diteruskan ke build.ps1
# -Force      pasang ulang bahan (llama-server, venv, Applio). TIDAK ikut menimpa config.json hasil build.

param(
    [ValidateSet("auto", "cuda", "cuda13", "vulkan", "rocm", "cpu")][string]$Llama = "auto",
    [string]$LlamaTag = "",
    [string]$PiperVoice = "id_ID-news_tts-medium",
    [string]$ApplioRef = "main",
    [string]$Gguf = "",
    [string]$Voices = "",
    [switch]$NoTools,
    [switch]$SkipTest,
    [switch]$SetupOnly,
    [switch]$Force
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Pkg = Split-Path $PSScriptRoot -Parent
$Deps = Join-Path $Pkg "deps"
$Tmp = Join-Path $Pkg "build\_tmp"
$BinDir = Join-Path $Deps "bin"
$LlamaDir = Join-Path $Deps "llama.cpp"
$VoiceDir = Join-Path $Deps "voice"
$ApplioDir = Join-Path $VoiceDir "applio"
$Venv = Join-Path $VoiceDir "venv"
$VPy = Join-Path $Venv "Scripts\python.exe"
$PiperDir = Join-Path $VoiceDir "piper"
$UvExe = Join-Path $BinDir "uv.exe"

function Say([string]$m) { Write-Host $m }

function Run-Native {
    param([string]$Exe, [string[]]$ArgList)
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) { throw "GAGAL: $Exe (exit code $LASTEXITCODE). Kirim output di atas ke Claude." }
}

function Get-File([string]$Url, [string]$Dest) {
    $old = $ProgressPreference; $ProgressPreference = "SilentlyContinue"      # tanpa bilah progres: jauh lebih cepat di PowerShell 5.1
    try {
        for ($i = 1; $i -le 3; $i++) {
            try { Invoke-WebRequest -Uri $Url -OutFile $Dest -UseBasicParsing; return }
            catch { if ($i -eq 3) { throw "Gagal mengunduh $Url : $($_.Exception.Message)" }; Start-Sleep -Seconds 3 }
        }
    } finally { $ProgressPreference = $old }
}

function Get-Page([string]$Url) {
    $old = $ProgressPreference; $ProgressPreference = "SilentlyContinue"
    try { return (Invoke-WebRequest -Uri $Url -UseBasicParsing).Content } finally { $ProgressPreference = $old }
}

# ---------- llama.cpp: cari rilis tanpa API GitHub (API dibatasi lajunya, dan tag "latest" di repo ini bukan rilis biner) ----------
function Get-LlamaTags {
    $html = Get-Page "https://github.com/ggml-org/llama.cpp/releases"
    $tags = @([regex]::Matches($html, 'releases/tag/(b\d+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    return @($tags | Sort-Object { [int]$_.Substring(1) } -Descending)
}

function Get-LlamaAssets([string]$Tag) {
    $html = Get-Page "https://github.com/ggml-org/llama.cpp/releases/expanded_assets/$Tag"
    return @([regex]::Matches($html, 'releases/download/[^/"]+/([^"]+\.zip)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
}

function Select-LlamaAsset([string[]]$Assets, [string]$Tag, [string]$Variant) {
    $re = ""
    if ($Variant -eq "cpu") { $re = '^llama-' + $Tag + '-bin-win-cpu-x64\.zip$' }
    elseif ($Variant -eq "vulkan") { $re = '^llama-' + $Tag + '-bin-win-vulkan-x64\.zip$' }
    elseif ($Variant -eq "cuda") { $re = '^llama-' + $Tag + '-bin-win-cuda-12\.[0-9]+-x64\.zip$' }
    elseif ($Variant -eq "cuda13") { $re = '^llama-' + $Tag + '-bin-win-cuda-13\.[0-9]+-x64\.zip$' }
    elseif ($Variant -eq "rocm") { $re = '^llama-' + $Tag + '-bin-win-rocm-[0-9.]+-x64\.zip$' }
    else { return $null }
    $hit = @($Assets | Where-Object { $_ -match $re } | Select-Object -First 1)
    if ($hit.Count -eq 0) { return $null }
    return [string]$hit[0]
}

function Select-CudartAsset([string[]]$Assets, [string]$MainAsset) {
    if ($MainAsset -notmatch 'cuda-([0-9.]+)-x64') { return $null }
    $want = 'cudart-llama-bin-win-cuda-' + $Matches[1] + '-x64.zip'
    $hit = @($Assets | Where-Object { $_ -eq $want } | Select-Object -First 1)
    if ($hit.Count -eq 0) { return $null }
    return [string]$hit[0]
}

function Get-VariantFromGpu([string]$GpuNames) {
    if ($GpuNames -match "NVIDIA") { return "cuda" }
    if ($GpuNames -match "AMD|Radeon") { return "vulkan" }      # ROCm Windows hanya untuk GPU tertentu; Vulkan jalan di semua AMD
    if ($GpuNames -match "Intel.*Arc|Arc.*Graphics") { return "vulkan" }
    return "cpu"                                                # Intel UHD/iGPU biasa: CPU umumnya lebih stabil
}

function Expand-Zip([string]$Zip, [string]$Dest) {
    New-Item -ItemType Directory -Force -Path $Dest | Out-Null
    Expand-Archive -Path $Zip -DestinationPath $Dest -Force
}

# ---------- mulai ----------
New-Item -ItemType Directory -Force -Path $Deps, $Tmp, $BinDir, $VoiceDir, $PiperDir | Out-Null
$drive = (Split-Path -Qualifier $Pkg).TrimEnd(":")
try {
    $freeGB = [math]::Round((Get-PSDrive -Name $drive).Free / 1GB, 1)
    if ($freeGB -lt 6) { throw "Ruang disk kosong hanya $freeGB GB di drive ${drive}:. Butuh minimal ~6 GB untuk bahan build." }
} catch [System.Management.Automation.ItemNotFoundException] { }

Say "== TalkCraft setup =="
Say "Bahan build disimpan di: $Deps"

# 1) uv (standalone: tidak butuh Python terpasang)
if (-not (Test-Path $UvExe) -or $Force) {
    Say "[1/6] Mengunduh uv..."
    $zip = Join-Path $Tmp "uv.zip"
    Get-File "https://github.com/astral-sh/uv/releases/latest/download/uv-x86_64-pc-windows-msvc.zip" $zip
    $x = Join-Path $Tmp "uv_x"
    if (Test-Path $x) { Remove-Item $x -Recurse -Force }
    Expand-Zip $zip $x
    $f = Get-ChildItem $x -Recurse -Filter "uv.exe" -File | Select-Object -First 1
    if (-not $f) { throw "uv.exe tidak ada di dalam unduhan uv." }
    Copy-Item $f.FullName $UvExe -Force
    Remove-Item $zip, $x -Recurse -Force
} else { Say "[1/6] uv sudah ada." }
$env:PATH = $BinDir + ";" + $env:PATH

# 2) llama-server
$variant = $Llama
$gpuInfo = ""
if ($variant -eq "auto") {
    try { $gpuInfo = (@(Get-CimInstance Win32_VideoController -ErrorAction Stop | ForEach-Object { $_.Name }) -join " | ") } catch { $gpuInfo = "" }
    $variant = Get-VariantFromGpu $gpuInfo
    Say "[2/6] GPU terdeteksi: $(if ($gpuInfo) { $gpuInfo } else { '(tidak terbaca)' })  ->  llama-server varian: $variant  (ubah dengan -Llama cpu|vulkan|cuda|rocm)"
} else { Say "[2/6] llama-server varian: $variant (dipilih manual)" }
$llamaMarker = Join-Path $LlamaDir "VERSION.txt"
$haveLlama = (Test-Path (Join-Path $LlamaDir "llama-server.exe")) -or [bool](Get-ChildItem $LlamaDir -Recurse -Filter "llama-server.exe" -ErrorAction SilentlyContinue | Select-Object -First 1)
$markText = $(if (Test-Path $llamaMarker) { (Get-Content $llamaMarker -Raw) } else { "" })
$sameVariant = ($markText -match ("variant=" + [regex]::Escape($variant) + "(\r|\n|$)")) -and (-not $LlamaTag -or $markText -match ("tag=" + [regex]::Escape($LlamaTag) + "(\r|\n|$)"))
if ($haveLlama -and $sameVariant -and -not $Force) {
    Say "      llama-server sudah ada ($($markText.Trim() -replace '\s+', ' '))."
} else {
    $tags = $(if ($LlamaTag) { @($LlamaTag) } else { @(Get-LlamaTags | Select-Object -First 8) })
    if ($tags.Count -eq 0) { throw "Daftar rilis llama.cpp tidak terbaca (periksa internet). Atau isi -LlamaTag bNNNN." }
    $pick = $null; $pickAssets = @(); $pickTag = ""; $cudart = $null
    foreach ($t in $tags) {
        $as = @(Get-LlamaAssets $t)
        $a = Select-LlamaAsset $as $t $variant
        if (-not $a) { continue }
        $c = $null
        if ($variant -eq "cuda" -or $variant -eq "cuda13") {
            $c = Select-CudartAsset $as $a
            if (-not $c) { continue }            # CUDA butuh berkas cudart; rilis yang belum lengkap dilewati
        }
        $pick = $a; $pickTag = $t; $cudart = $c; break
    }
    if (-not $pick) { throw "Tidak ada berkas llama.cpp varian '$variant' untuk Windows di rilis yang diperiksa ($($tags -join ', ')). Coba varian lain (-Llama cpu) atau -LlamaTag." }
    Say "      Mengunduh $pick (rilis $pickTag)..."
    if (Test-Path $LlamaDir) { Remove-Item $LlamaDir -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $LlamaDir | Out-Null
    $zip = Join-Path $Tmp $pick
    Get-File "https://github.com/ggml-org/llama.cpp/releases/download/$pickTag/$pick" $zip
    Expand-Zip $zip $LlamaDir
    Remove-Item $zip -Force
    if ($cudart) {
        Say "      Mengunduh $cudart ..."
        $zip2 = Join-Path $Tmp $cudart
        Get-File "https://github.com/ggml-org/llama.cpp/releases/download/$pickTag/$cudart" $zip2
        $exeDir = (Get-ChildItem $LlamaDir -Recurse -Filter "llama-server.exe" -File | Select-Object -First 1).DirectoryName
        if (-not $exeDir) { throw "llama-server.exe tidak ada di dalam $pick" }
        Expand-Zip $zip2 $exeDir
        Remove-Item $zip2 -Force
    }
    if (-not (Get-ChildItem $LlamaDir -Recurse -Filter "llama-server.exe" -File | Select-Object -First 1)) { throw "llama-server.exe tidak ada di dalam $pick" }
    [IO.File]::WriteAllText($llamaMarker, "variant=$variant`r`ntag=$pickTag`r`nasset=$pick`r`n", (New-Object Text.UTF8Encoding($false)))
}

# 3) Applio (kode saja)
if ($Force -and (Test-Path $ApplioDir)) { Remove-Item $ApplioDir -Recurse -Force }
if (-not (Test-Path (Join-Path $ApplioDir "core.py"))) {
    Say "[3/6] Mengunduh kode Applio ($ApplioRef)..."
    $zip = Join-Path $Tmp "applio.zip"
    Get-File "https://codeload.github.com/IAHispano/Applio/zip/$ApplioRef" $zip
    $x = Join-Path $Tmp "applio_x"
    if (Test-Path $x) { Remove-Item $x -Recurse -Force }
    Expand-Zip $zip $x
    $top = Get-ChildItem $x -Directory | Select-Object -First 1
    if (-not $top -or -not (Test-Path (Join-Path $top.FullName "core.py"))) { throw "Unduhan Applio tidak berisi core.py (ApplioRef '$ApplioRef' salah?)." }
    if (Test-Path $ApplioDir) { Remove-Item $ApplioDir -Recurse -Force }
    Move-Item $top.FullName $ApplioDir
    Remove-Item $zip, $x -Recurse -Force
} else { Say "[3/6] Applio sudah ada." }

# 4) venv Python 3.12 + paket ekspor (uv mengunduh Python-nya sendiri)
if ($Force -and (Test-Path $Venv)) { Remove-Item $Venv -Recurse -Force }
$reqOut = Join-Path $VoiceDir "requirements-export.txt"
$exportOk = Join-Path $Venv ".export_ok_v1"
if (-not (Test-Path $VPy)) {
    Say "[4/6] Membuat Python 3.12 khusus suara..."
    Run-Native $UvExe @("venv", "--python", "3.12", $Venv)
}
if (-not (Test-Path $exportOk)) {
    Say "[4/6] Memasang paket ekspor (torch CPU, transformers, librosa, dll.; beberapa menit)..."
    # Dari requirements-engine.txt Applio dibuang yang tak dipakai ekspor ONNX: onnxruntime-gpu + nvidia-* (GB), server, tensorboard, dll.
    $deny = '^(onnxruntime|nvidia-|tensorboard|matplotlib|edge-tts|fastapi|uvicorn|websockets|sounddevice|webrtcvad|beautifulsoup4|psutil)'
    $lines = @(Get-Content (Join-Path $ApplioDir "requirements-engine.txt") | Where-Object { $_.Trim() -and -not $_.Trim().StartsWith("#") -and ($_.Trim() -notmatch $deny) })
    $lines += @("onnxruntime", "onnxconverter-common")
    [IO.File]::WriteAllLines($reqOut, [string[]]$lines, (New-Object Text.UTF8Encoding($false)))
    Run-Native $UvExe @("pip", "install", "--python", $VPy, "-r", $reqOut,
        "--extra-index-url", "https://download.pytorch.org/whl/cpu", "--index-strategy", "unsafe-best-match")
    [IO.File]::WriteAllText($exportOk, "ok", (New-Object Text.UTF8Encoding($false)))
} else { Say "[4/6] Paket ekspor sudah terpasang." }

# 5) Piper (TTS offline). --no-deps seperti setup_voice.ps1 lama: tidak menimpa paket lain
$piperOnnx = Join-Path $PiperDir "$PiperVoice.onnx"
if (-not (Test-Path $piperOnnx)) {
    Say "[5/6] Memasang Piper + suara $PiperVoice ..."
    Run-Native $UvExe @("pip", "install", "--python", $VPy, "--no-deps", "piper-tts")
    Run-Native $UvExe @("pip", "install", "--python", $VPy, "pathvalidate")
    & $VPy -m piper.download_voices $PiperVoice --download-dir $PiperDir
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $piperOnnx)) {
        Say "Suara '$PiperVoice' tidak ditemukan. Daftar suara Piper yang tersedia:"
        & $VPy -m piper.download_voices | Select-String "id_|ms_"
        throw "Pilih nama suara dari daftar, lalu jalankan: setup.bat -PiperVoice <nama>"
    }
} else { Say "[5/6] Suara Piper $PiperVoice sudah ada." }

# 6) model pendukung RVC (contentvec, rmvpe, swift): diunduh sekali
$need = @("rvc\models\embedders\contentvec\pytorch_model.bin", "rvc\models\predictors\rmvpe.pt", "rvc\models\predictors\swift.onnx")
$missing = @($need | Where-Object { -not (Test-Path (Join-Path $ApplioDir $_)) })
if ($missing.Count -gt 0) {
    Say "[6/6] Mengunduh model pendukung RVC (~1 GB)..."
    Push-Location $ApplioDir
    try {
        Run-Native $VPy @("-c", "from rvc.lib.tools.prerequisites_download import prequisites_download_pipeline as p; p(False, True, False)")
    } finally { Pop-Location }
    $missing = @($need | Where-Object { -not (Test-Path (Join-Path $ApplioDir $_)) })
    if ($missing.Count -gt 0) { throw "Model pendukung masih kurang setelah unduh: $($missing -join ', ')" }
} else { Say "[6/6] Model pendukung RVC sudah ada." }

$llamaMark = $(if (Test-Path $llamaMarker) { (Get-Content $llamaMarker -Raw).Trim() -replace '\s+', ' ' } else { "" })
[IO.File]::WriteAllText((Join-Path $Deps "VERSIONS.txt"),
    "setup: $(Get-Date -Format 'yyyy-MM-dd HH:mm')`r`nllama.cpp: $llamaMark`r`nApplio ref: $ApplioRef`r`nPiper voice: $PiperVoice`r`n",
    (New-Object Text.UTF8Encoding($false)))
Say ""
Say "Bahan build siap di $Deps"

if ($SetupOnly) { Say "Selesai (-SetupOnly). Build: powershell -ExecutionPolicy Bypass -File build\build.ps1"; exit 0 }

# ---------- build ----------
Say ""
Say "== Build =="
$ba = @{ Llm = $Deps; PiperVoice = $PiperVoice }
if ($Gguf) { $ba.Gguf = $Gguf }
if ($Voices) { $ba.Voices = $Voices }
if ($NoTools) { $ba.NoTools = $true }
if ($SkipTest) { $ba.SkipTest = $true }
& (Join-Path $PSScriptRoot "build.ps1") @ba
