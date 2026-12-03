# make_tools.ps1 - merakit ALAT IMPOR SUARA (opsional) di dist\TalkCraft\tools\
# Dipakai tombol "Tambah suara" di UI untuk mengubah .pth (+ .index) menjadi voice.onnx.
# Berisi: Python embeddable + torch CPU + onnx + faiss + Applio (hanya kode; tanpa bobot/asset). Sekitar 0,5-1 GB.
# TIDAK diperlukan untuk memakai suara yang sudah dikonversi, jadi boleh tidak disertakan di paket sebar.
# Butuh internet hanya di sini (unduh Python + paket). Alat itu sendiri jalan offline.
#
# Pakai (dari folder paket ini):
#   powershell -ExecutionPolicy Bypass -File .\build\make_tools.ps1            # memakai deps\ dari setup.bat
#   powershell -ExecutionPolicy Bypass -File .\build\make_tools.ps1 -Llm C:\path\ke\llm
#   powershell -ExecutionPolicy Bypass -File .\build\make_tools.ps1 -Llm C:\path\ke\llm -Out D:\lain\TalkCraft
#
# -Llm    folder llm\ lama (sumber Applio di <Llm>\voice\applio; sama seperti build.ps1)
# -Out    folder hasil build (default dist\TalkCraft)
# -Force  pasang ulang semua paket

param(
    [string]$Llm = "",
    [string]$Out = "",
    [string]$PythonVersion = "3.12.10",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$Pkg = Split-Path $PSScriptRoot -Parent
if (-not $Out) { $Out = Join-Path $Pkg "dist\TalkCraft" }
if (-not $Llm) { $Llm = Join-Path $Pkg "deps" }       # default: bahan dari setup.bat (deps\)
if (-not (Test-Path $Llm)) { throw "Folder bahan build tidak ada: $Llm. Jalankan setup.bat dulu (atau isi -Llm <folder>)." }
$Llm = (Resolve-Path $Llm).Path
$localUv = Join-Path $Llm "bin\uv.exe"
if (Test-Path $localUv) { $env:PATH = (Split-Path $localUv) + ";" + $env:PATH }     # uv dari setup.bat
$ApplioSrc = Join-Path $Llm "voice\applio"
if (-not (Test-Path (Join-Path $ApplioSrc "core.py"))) { throw "Applio tidak ada di $ApplioSrc (jalankan setup.bat dulu)." }
$BuildTmp = Join-Path $Pkg "build\_tmp"
$Tools = Join-Path $Out "tools"
$PyDir = Join-Path $Tools "python"
$Site = Join-Path $PyDir "Lib\site-packages"
$ToolPy = Join-Path $PyDir "python.exe"
$ApplioOut = Join-Path $Tools "applio"
New-Item -ItemType Directory -Force -Path $BuildTmp, $PyDir, $Site | Out-Null

function Run-Native {
    param([string]$Exe, [string[]]$ArgList)
    & $Exe @ArgList
    if ($LASTEXITCODE -ne 0) { throw "GAGAL: $Exe (exit code $LASTEXITCODE). Kirim output di atas ke Claude." }
}
function Size-Of($p) {
    if (-not (Test-Path $p)) { return "-" }
    $s = (Get-ChildItem $p -Recurse -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    if ($s -ge 1GB) { return ("{0:N2} GB" -f ($s / 1GB)) } else { return ("{0:N0} MB" -f ($s / 1MB)) }
}

# ---------- 1) Python embeddable ----------
if ($Force -and (Test-Path $Site)) { Remove-Item $Site -Recurse -Force; New-Item -ItemType Directory -Force -Path $Site | Out-Null }
if (-not (Test-Path $ToolPy)) {
    Write-Host "[1/5] Mengunduh Python $PythonVersion embeddable..."
    $zip = Join-Path $BuildTmp "pyembed_tools.zip"
    Invoke-WebRequest -Uri "https://www.python.org/ftp/python/$PythonVersion/python-$PythonVersion-embed-amd64.zip" -OutFile $zip -UseBasicParsing
    Expand-Archive -Path $zip -DestinationPath $PyDir -Force
    Remove-Item $zip -Force
} else { Write-Host "[1/5] Python alat sudah ada." }
$short = ($PythonVersion -split "\.")[0..1] -join ""
[IO.File]::WriteAllText((Join-Path $PyDir "python$short._pth"), "python$short.zip`r`n.`r`nLib\site-packages`r`nimport site`r`n", (New-Object Text.UTF8Encoding($false)))

# ---------- 2) uv + venv sementara (alat bantu build, tidak ikut paket) ----------
Write-Host "[2/5] Menyiapkan uv..."
$uv = Get-Command uv -CommandType Application -ErrorAction SilentlyContinue
if ($uv) { $uvExe = @($uv.Source); $uvArgs = @() }
else {
    $basePy = Join-Path $Llm "venv\Scripts\python.exe"
    if (-not (Test-Path $basePy)) { $basePy = "python" }
    Run-Native $basePy @("-m", "pip", "install", "-q", "-U", "uv")
    $uvExe = @($basePy); $uvArgs = @("-m", "uv")
}
$script:UvPath = [string]($uvExe | Select-Object -First 1)
if (-not $script:UvPath) { throw "uv tidak ketemu (Get-Command uv kosong dan python dasar tidak ada). Pasang uv atau pastikan <Llm>\venv ada." }
Write-Host "      uv: $script:UvPath $($uvArgs -join ' ')"
function Uv { param([string[]]$A) Run-Native $script:UvPath (@($uvArgs) + @($A)) }
function Uv-Try { param([string[]]$A) & $script:UvPath (@($uvArgs) + @($A)); return ($LASTEXITCODE -eq 0) }
$BVenv = Join-Path $BuildTmp "venv"
$BPy = Join-Path $BVenv "Scripts\python.exe"
if (-not (Test-Path $BPy)) { Uv @("venv", "--python", $PythonVersion.Substring(0, 4), $BVenv) }

# ---------- 3) paket: torch CPU (versi sama dgn venv Applio) + onnx + faiss ----------
$marker = Join-Path $Site ".tools_ok_v3"
if (-not (Test-Path $marker)) {
    # pasang bersih: sisa pasangan sebelumnya (mis. torch yang rusak karena dipangkas) dibuang dulu
    if (Test-Path $Site) { Remove-Item $Site -Recurse -Force }
    New-Item -ItemType Directory -Force -Path $Site | Out-Null
    $ver = ""
    $vp = Join-Path $Llm "voice\venv\Scripts\python.exe"
    if (Test-Path $vp) {
        $old = $ErrorActionPreference; $ErrorActionPreference = "Continue"
        $ver = ("" + (& $vp -c "import torch; print(torch.__version__.split('+')[0])" 2>$null | Select-Object -First 1)).Trim()
        $ErrorActionPreference = $old
    }
    $torchSpec = $(if ($ver -match '^\d+\.\d+') { "torch==$ver" } else { "torch" })
    Write-Host "[3/5] Memasang $torchSpec (CPU) + onnx + faiss (besar, sabar)..."
    $torchArgs = @("--extra-index-url", "https://download.pytorch.org/whl/cpu", "--index-strategy", "unsafe-best-match")
    $okTorch = Uv-Try (@("pip", "install", "--python", $BPy, "--target", $Site, $torchSpec) + $torchArgs)
    if (-not $okTorch) {
        if ($torchSpec -eq "torch") { throw "Pemasangan torch (CPU) gagal. Periksa koneksi internet / download.pytorch.org. Kirim output di atas ke Claude." }
        Write-Host "      $torchSpec tidak tersedia untuk CPU; memakai torch terbaru yang tersedia (uji akhir akan memeriksa ekspornya)."
        Uv (@("pip", "install", "--python", $BPy, "--target", $Site, "torch") + $torchArgs)
    }
    Uv @("pip", "install", "--python", $BPy, "--target", $Site, "numpy", "onnx", "onnxruntime", "onnxconverter-common", "faiss-cpu", "scikit-learn")
    # pangkas HANYA yang pasti tidak diimpor (torch\testing, _inductor dll. diimpor torch saat start: jangan dihapus)
    $t = Join-Path $Site "torch\include"
    if (Test-Path $t) { Remove-Item $t -Recurse -Force -ErrorAction SilentlyContinue }
    Get-ChildItem (Join-Path $Site "torch\lib") -Filter "*.lib" -File -ErrorAction SilentlyContinue | Remove-Item -Force
} else { Write-Host "[3/5] Paket alat sudah terpasang (pakai -Force untuk ulang)." }

# ---------- 4) Applio (kode saja) + skrip ekspor ----------
Write-Host "[4/5] Menyalin Applio (tanpa bobot model/venv/asset audio) dan skrip ekspor..."
$xd = @(".git", "__pycache__", "logs", "venv", "env", ".venv") + @(
    (Join-Path $ApplioSrc "rvc\models"), (Join-Path $ApplioSrc "assets\audios"), (Join-Path $ApplioSrc "assets\datasets"),
    (Join-Path $ApplioSrc "assets\zips"), (Join-Path $ApplioSrc "assets\ffmpeg"), (Join-Path $ApplioSrc "logs"))
& robocopy $ApplioSrc $ApplioOut /E /XD @xd /XF "*.pyc" "*.pth" "*.index" "*.onnx" "*.bin" /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw "robocopy Applio gagal ($LASTEXITCODE)" }
$global:LASTEXITCODE = 0
Copy-Item (Join-Path $Pkg "build\export_rvc_onnx.py") $Tools -Force
[IO.File]::WriteAllText((Join-Path $Tools "README.txt"),
"Alat impor suara (opsional). Dipakai tombol 'Tambah suara' di aplikasi.`r`nUbah .pth (+ .index) RVC v1/v2 (dengan f0) menjadi models\voices\<nama>\voice.onnx.`r`nTidak perlu untuk memakai suara yang sudah dikonversi; folder ini boleh dihapus.`r`nDirakit oleh build\make_tools.ps1.`r`n",
(New-Object Text.UTF8Encoding($false)))

# ---------- 5) uji (modul yang kurang dipasang otomatis, lalu diuji ulang) ----------
Write-Host "[5/5] Menguji alat..."
$pipMap = @{ sklearn = "scikit-learn"; cv2 = "opencv-python-headless"; yaml = "pyyaml"; PIL = "pillow"; skimage = "scikit-image" }
$torchIdx = @("--extra-index-url", "https://download.pytorch.org/whl/cpu", "--index-strategy", "unsafe-best-match")
function Tool-Run([string]$Code, [string]$Cwd) {
    $eap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    Push-Location $Cwd
    $o = & $ToolPy -W ignore -c $Code 2>&1
    $c = $LASTEXITCODE
    Pop-Location
    $ErrorActionPreference = $eap
    return @{ Out = ($o | Out-String).Trim(); Code = $c }
}
$applioCode = "import sys; sys.path.insert(0, '.'); from rvc.lib.algorithm.synthesizers import Synthesizer; from rvc.lib.algorithm.normalization import LayerNorm; print('Applio Synthesizer OK')"
$r2 = $null
for ($i = 0; $i -lt 8; $i++) {
    $r2 = Tool-Run $applioCode $ApplioOut
    if ($r2.Code -eq 0) { break }
    $m = [regex]::Match($r2.Out, "No module named '([\w\.\-]+)'")
    if (-not $m.Success) { break }
    $mod = $m.Groups[1].Value.Split(".")[0]
    $pipName = $(if ($pipMap.ContainsKey($mod)) { $pipMap[$mod] } else { $mod })
    Write-Host "      Applio butuh '$mod' -> memasang $pipName ..."
    if ($mod -eq "torchaudio") {
        # harus cocok dgn versi torch; --no-deps supaya torch yang sudah ada tidak ditimpa
        $tv = (Tool-Run "import torch; print(torch.__version__.split('+')[0])" $Tools).Out.Trim()
        try { Uv (@("pip", "install", "--python", $BPy, "--target", $Site, "--no-deps", "torchaudio==$tv") + $torchIdx) }
        catch {
            Write-Host "      torchaudio==$tv tidak tersedia; mencoba versi terbaru..."
            Uv (@("pip", "install", "--python", $BPy, "--target", $Site, "--no-deps", "torchaudio") + $torchIdx)
        }
    } else {
        Uv @("pip", "install", "--python", $BPy, "--target", $Site, $pipName)
    }
}
$r1 = Tool-Run "import torch, onnx, onnxruntime, numpy, faiss, sklearn; print('torch', torch.__version__, '| onnxruntime', onnxruntime.__version__, '| faiss', faiss.__version__)" $Tools
$tmpx = Join-Path $BuildTmp "smoke.onnx"
$r3 = Tool-Run "import torch; torch.onnx.export(torch.nn.Linear(2, 2).eval(), (torch.zeros(1, 2),), r'$tmpx', dynamo=False); print('ekspor ONNX (torch.onnx.export) OK')" $Tools
Remove-Item $tmpx -Force -ErrorAction SilentlyContinue
Write-Host $r1.Out
Write-Host $r2.Out
Write-Host $r3.Out
if ($r1.Code -ne 0 -or $r2.Code -ne 0 -or $r3.Code -ne 0) {
    throw "Uji alat GAGAL (lihat pesan di atas). Kirim ke Claude. Penanda selesai tidak ditulis, jadi menjalankan ulang akan memasang ulang bersih."
}
Set-Content $marker "ok"

Write-Host ""
Write-Host ("Selesai: {0} ({1})" -f $Tools, (Size-Of $Tools))
Write-Host "Jalankan aplikasi, lalu pakai tombol 'Tambah suara' (atau taruh .pth di models\voices dan tekan Konversi)."
