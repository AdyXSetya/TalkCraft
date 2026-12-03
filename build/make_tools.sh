#!/usr/bin/env bash
# make_tools.sh - merakit ALAT IMPOR SUARA (opsional) di dist/TalkCraft/tools/ (Linux). Padanan make_tools.ps1.
# Dipakai tombol "Tambah suara" di UI untuk mengubah .pth (+ .index) menjadi voice.onnx.
# Berisi: Python standalone + torch CPU + onnx + faiss + Applio (hanya kode; tanpa bobot/asset). Sekitar 0,7-1 GB.
# TIDAK diperlukan untuk memakai suara yang sudah dikonversi, jadi boleh tidak disertakan di paket sebar.
#
#   ./build/make_tools.sh                       # memakai deps/ dari setup.sh
#   ./build/make_tools.sh --llm /path/ke/deps --out /path/ke/TalkCraft
#   --force   pasang ulang semua paket

set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

LLM=""; OUT=""; PYVER="3.12"; FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --llm) LLM="$2"; shift 2 ;; --out) OUT="$2"; shift 2 ;; --python-version) PYVER="$2"; shift 2 ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "opsi tidak dikenal: $1" ;;
    esac
done
[ -n "$OUT" ] || OUT="$PKG/dist/TalkCraft"
[ -n "$LLM" ] || LLM="$PKG/deps"
[ -d "$LLM" ] || die "folder bahan build tidak ada: $LLM. Jalankan ./setup.sh dulu (atau isi --llm <folder>)."
LLM="$(cd "$LLM" && pwd)"; DEPS="$LLM"
APPLIO_SRC="$LLM/voice/applio"
[ -f "$APPLIO_SRC/core.py" ] || die "Applio tidak ada di $APPLIO_SRC (jalankan ./setup.sh dulu)."
require_uv
BUILD_TMP="$PKG/build/_tmp"; TOOLS="$OUT/tools"; PYDIR="$TOOLS/python"; APPLIO_OUT="$TOOLS/applio"
mkdir -p "$BUILD_TMP" "$TOOLS"

# ---------- 1) Python standalone ----------
if [ "$FORCE" = 1 ] && [ -d "$PYDIR" ]; then rm -rf "$PYDIR"; fi
if [ ! -x "$PYDIR/bin/python3" ]; then say "[1/5] Menyiapkan Python $PYVER standalone untuk alat..."; else say "[1/5] Python alat sudah ada."; fi
python_standalone "$PYVER" "$PYDIR" "$LLM/pythons"
TPY="$(py_bin "$PYDIR")"; SITE="$(py_site "$PYDIR")"; mkdir -p "$SITE"
marker="$SITE/.tools_ok_v3"

# ---------- 2) uv ----------
say "[2/5] uv: $UV"
TORCH_IDX=(--extra-index-url https://download.pytorch.org/whl/cpu --index-strategy unsafe-best-match)

# ---------- 3) paket: torch CPU (versi sama dgn venv Applio) + onnx + faiss ----------
if [ ! -f "$marker" ]; then
    # pasang bersih: sisa pasangan sebelumnya (mis. torch yang rusak) dibuang dulu
    find "$SITE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
    ver=""
    vp="$LLM/voice/venv/bin/python"
    if [ -x "$vp" ]; then ver="$("$vp" -W ignore -c "import torch; print(torch.__version__.split('+')[0])" 2>/dev/null | sed -n '1p' || true)"; fi
    if printf '%s' "$ver" | grep -qE '^[0-9]+\.[0-9]+'; then torch_spec="torch==$ver"; else torch_spec="torch"; ver=""; fi
    # x86_64: torch dari PyPI di Linux menarik paket CUDA (GB). Varian "+cpu" hanya ada di indeks PyTorch CPU -> pin itu.
    if [ "$ARCH" = x86_64 ] && [ -n "$ver" ]; then torch_spec="torch==$ver+cpu"; fi
    say "[3/5] Memasang $torch_spec (CPU) + onnx + faiss (besar, sabar)..."
    if ! "$UV" pip install --python "$TPY" --target "$SITE" "$torch_spec" "${TORCH_IDX[@]}"; then
        [ "$torch_spec" = "torch" ] && die "pemasangan torch (CPU) gagal. Periksa koneksi internet / download.pytorch.org. Kirim output di atas ke Claude."
        say "      $torch_spec tidak tersedia untuk CPU; memakai torch terbaru yang tersedia (uji akhir akan memeriksa ekspornya)."
        if [ "$ARCH" = x86_64 ]; then
            "$UV" pip install --python "$TPY" --target "$SITE" torch --index-url https://download.pytorch.org/whl/cpu
        else
            "$UV" pip install --python "$TPY" --target "$SITE" torch
        fi
    fi
    "$UV" pip install --python "$TPY" --target "$SITE" numpy onnx onnxruntime onnxconverter-common faiss-cpu scikit-learn
    if [ -d "$SITE/nvidia" ]; then die "paket CUDA (nvidia-*) ikut terpasang di tools: torch yang terpasang bukan varian CPU. Hapus $PYDIR lalu ulangi."; fi
    # pangkas HANYA yang pasti tidak diimpor (torch/testing, _inductor dll. diimpor torch saat start: jangan dihapus)
    rm -rf "$SITE/torch/include"
    find "$SITE/torch/lib" -maxdepth 1 -name '*.a' -delete 2>/dev/null || true
else
    say "[3/5] Paket alat sudah terpasang (pakai --force untuk ulang)."
fi

# ---------- 4) Applio (kode saja) + skrip ekspor ----------
say "[4/5] Menyalin Applio (tanpa bobot model/venv/asset audio) dan skrip ekspor..."
rm -rf "$APPLIO_OUT"; mkdir -p "$APPLIO_OUT"
tar -C "$APPLIO_SRC" -cf - \
    --exclude='./.git' --exclude='__pycache__' --exclude='./logs' --exclude='./venv' --exclude='./env' --exclude='./.venv' \
    --exclude='./rvc/models' --exclude='./assets/audios' --exclude='./assets/datasets' --exclude='./assets/zips' --exclude='./assets/ffmpeg' \
    --exclude='*.pyc' --exclude='*.pth' --exclude='*.index' --exclude='*.onnx' --exclude='*.bin' . | tar -C "$APPLIO_OUT" -xf -
cp "$PKG/build/export_rvc_onnx.py" "$TOOLS/"
cat > "$TOOLS/README.txt" <<'EOF'
Alat impor suara (opsional). Dipakai tombol 'Tambah suara' di aplikasi.
Ubah .pth (+ .index) RVC v1/v2 (dengan f0) menjadi models/voices/<nama>/voice.onnx.
Tidak perlu untuk memakai suara yang sudah dikonversi; folder ini boleh dihapus.
Dirakit oleh build/make_tools.sh.
EOF

# ---------- 5) uji (modul yang kurang dipasang otomatis, lalu diuji ulang) ----------
say "[5/5] Menguji alat..."
pip_name() { case "$1" in sklearn) echo scikit-learn ;; cv2) echo opencv-python-headless ;; yaml) echo pyyaml ;; PIL) echo pillow ;; skimage) echo scikit-image ;; *) echo "$1" ;; esac; }
tool_run() { ( cd "$2" && "$TPY" -W ignore -c "$1" 2>&1 ); }
applio_code="import sys; sys.path.insert(0, '.'); from rvc.lib.algorithm.synthesizers import Synthesizer; from rvc.lib.algorithm.normalization import LayerNorm; print('Applio Synthesizer OK')"
r2=""; rc2=1
for _ in 1 2 3 4 5 6 7 8; do
    set +e; r2="$(tool_run "$applio_code" "$APPLIO_OUT")"; rc2=$?; set -e
    [ "$rc2" = 0 ] && break
    mod="$(printf '%s' "$r2" | grep -oE "No module named '[A-Za-z0-9_.-]+'" | sed -n '1p' | sed -E "s/No module named '([^'.]+).*/\1/" || true)"
    [ -n "$mod" ] || break
    pn="$(pip_name "$mod")"
    say "      Applio butuh '$mod' -> memasang $pn ..."
    if [ "$mod" = torchaudio ]; then
        tv="$(tool_run "import torch; print(torch.__version__.split('+')[0])" "$TOOLS" | sed -n '1p')"
        # harus cocok dgn versi torch; --no-deps supaya torch yang sudah ada tidak ditimpa
        spec="torchaudio==$tv"; [ "$ARCH" = x86_64 ] && spec="torchaudio==$tv+cpu"
        "$UV" pip install --python "$TPY" --target "$SITE" --no-deps "$spec" "${TORCH_IDX[@]}" \
          || { say "      $spec tidak tersedia; mencoba versi terbaru..."; "$UV" pip install --python "$TPY" --target "$SITE" --no-deps torchaudio "${TORCH_IDX[@]}"; }
    else
        "$UV" pip install --python "$TPY" --target "$SITE" "$pn"
    fi
done
set +e
r1="$(tool_run "import torch, onnx, onnxruntime, numpy, faiss, sklearn; print('torch', torch.__version__, '| onnxruntime', onnxruntime.__version__, '| faiss', faiss.__version__)" "$TOOLS")"; rc1=$?
tmpx="$BUILD_TMP/smoke.onnx"
r3="$(tool_run "import torch; torch.onnx.export(torch.nn.Linear(2, 2).eval(), (torch.zeros(1, 2),), r'$tmpx', dynamo=False); print('ekspor ONNX (torch.onnx.export) OK')" "$TOOLS")"; rc3=$?
set -e
rm -f "$tmpx"
say "$r1"; say "$r2"; say "$r3"
if [ "$rc1" != 0 ] || [ "$rc2" != 0 ] || [ "$rc3" != 0 ]; then
    die "uji alat GAGAL (lihat pesan di atas). Kirim ke Claude. Penanda selesai tidak ditulis, jadi menjalankan ulang akan memasang ulang bersih."
fi
find "$TOOLS" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
touch "$marker"

say ""
say "Selesai: $TOOLS ($(size_of "$TOOLS"))"
say "Jalankan aplikasi, lalu pakai tombol 'Tambah suara' (atau taruh .pth di models/voices dan tekan Konversi)."
