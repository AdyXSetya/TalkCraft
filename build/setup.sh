#!/usr/bin/env bash
# setup.sh - menyiapkan SEMUA bahan build di deps/ lalu menjalankan build.sh. Padanan Linux dari setup.bat / setup.ps1.
# Butuh internet hanya di sini; hasil build jalan offline. Python sistem TIDAK diperlukan (uv mengunduh Python sendiri).
#
# Prasyarat sistem (hampir semua distro sudah punya): bash, curl, tar, gzip, coreutils.
#   Ubuntu/Debian minimal:  sudo apt install curl ca-certificates tar libgomp1
#   Opsional: zenity (dialog pilih folder), libvulkan1 + mesa-vulkan-drivers (llama-server varian Vulkan)
#
# Yang disiapkan (susunan sama dengan Windows):
#   deps/bin/uv                pengelola paket Python
#   deps/llama.cpp/            llama-server (rilis resmi llama.cpp untuk Linux; varian dipilih otomatis sesuai GPU)
#   deps/voice/applio/         kode Applio (RVC) + model pendukung (contentvec, rmvpe, swift)
#   deps/voice/venv/           Python 3.12 + torch CPU + paket ekspor ONNX
#   deps/voice/piper/          suara Piper (TTS offline)
#
# Pakai:
#   ./setup.sh                          # siapkan bahan + build
#   ./setup.sh --llama cpu              # paksa llama-server CPU
#   ./setup.sh --llama vulkan           # AMD / Intel Arc (butuh libvulkan1)
#   ./setup.sh --setup-only             # hanya bahan, tanpa build
#   ./setup.sh --gguf /path/x.gguf      # (opsional) bundel satu model LLM ke hasil build
#
#   --llama auto|cuda|cuda13|vulkan|rocm|cpu   (auto: NVIDIA->cuda 12.8 bila driver >= 570, AMD/Arc->vulkan, lainnya->cpu)
#                                              rocm = ROCm sistem harus sudah terpasang; cuda13 butuh driver NVIDIA >= 580
#   --llama-tag bNNNN       tag rilis llama.cpp (kosong = rilis terbaru yang berkas varian-nya lengkap)
#   --applio-ref REF        cabang/tag/commit Applio (default main)
#   --piper-voice NAMA      suara Piper (default id_ID-news_tts-medium)
#   --setup-only            berhenti setelah bahan siap
#   --force                 pasang ulang bahan (llama-server, venv, Applio)
#   Diteruskan ke build.sh: --gguf --voices --no-tools --skip-test --ort cpu|cuda

set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

LLAMA=auto; LLAMA_TAG=""; PIPER_VOICE="id_ID-news_tts-medium"; APPLIO_REF="main"; SETUP_ONLY=0; FORCE=0
BUILD_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --llama)       LLAMA="$2"; shift 2 ;;
        --llama-tag)   LLAMA_TAG="$2"; shift 2 ;;
        --applio-ref)  APPLIO_REF="$2"; shift 2 ;;
        --piper-voice) PIPER_VOICE="$2"; BUILD_ARGS+=(--piper-voice "$2"); shift 2 ;;
        --setup-only)  SETUP_ONLY=1; shift ;;
        --force)       FORCE=1; shift ;;
        --gguf|--voices|--ort) BUILD_ARGS+=("$1" "$2"); shift 2 ;;
        --no-tools|--skip-test) BUILD_ARGS+=("$1"); shift ;;
        -h|--help)     sed -n '2,36p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "opsi tidak dikenal: $1 (lihat ./setup.sh --help)" ;;
    esac
done
case "$LLAMA" in auto|cuda|cuda13|vulkan|rocm|cpu) ;; *) die "--llama harus auto|cuda|cuda13|vulkan|rocm|cpu" ;; esac

DEPS="$PKG/deps"; TMP="$PKG/build/_tmp"
BIN="$DEPS/bin"; LLAMA_DIR="$DEPS/llama.cpp"; VOICE="$DEPS/voice"
APPLIO="$VOICE/applio"; VENV="$VOICE/venv"; PIPER_DIR="$VOICE/piper"
mkdir -p "$DEPS" "$TMP" "$BIN" "$VOICE" "$PIPER_DIR"

need curl "Pasang: sudo apt install curl ca-certificates"
need tar  "Pasang: sudo apt install tar"
need gzip "Pasang: sudo apt install gzip"

say "== TalkCraft setup (Linux $ARCH$(is_wsl && echo ', WSL2')) =="
say "Bahan build disimpan di: $DEPS"
free="$(free_gb "$DEPS")"
awk -v f="${free:-0}" 'BEGIN { exit !(f < 6) }' && die "Ruang disk kosong hanya ${free} GB. Butuh minimal ~6 GB untuk bahan build."

# ---------- 1) uv ----------
if [ ! -x "$BIN/uv" ] || [ "$FORCE" = 1 ]; then
    say "[1/6] Mengunduh uv..."
    fetch "https://github.com/astral-sh/uv/releases/latest/download/uv-${UV_TRIPLE}.tar.gz" "$TMP/uv.tgz"
    rm -rf "$TMP/uv_x"; mkdir -p "$TMP/uv_x"
    tar -xzf "$TMP/uv.tgz" -C "$TMP/uv_x"
    f="$(find "$TMP/uv_x" -type f -name uv | sed -n '1p')"
    [ -n "$f" ] || die "berkas uv tidak ada di dalam unduhan uv."
    install -m 0755 "$f" "$BIN/uv"
    rm -rf "$TMP/uv.tgz" "$TMP/uv_x"
else
    say "[1/6] uv sudah ada."
fi
UV="$BIN/uv"; export PATH="$BIN:$PATH"

# ---------- 2) llama-server ----------
nvidia_smi() {
    if command -v nvidia-smi >/dev/null 2>&1; then command -v nvidia-smi
    elif [ -x /usr/lib/wsl/lib/nvidia-smi ]; then echo /usr/lib/wsl/lib/nvidia-smi; fi
}
gpu_names=""; driver_major=0
detect_gpu() {
    local smi names="" v d vend
    smi="$(nvidia_smi || true)"
    if [ -n "$smi" ]; then
        names="$("$smi" --query-gpu=name --format=csv,noheader 2>/dev/null | paste -sd'|' || true)"
        v="$("$smi" --query-gpu=driver_version --format=csv,noheader 2>/dev/null | sed -n '1p' || true)"
        driver_major="$(printf '%s' "$v" | cut -d. -f1 | tr -dc '0-9')"; driver_major="${driver_major:-0}"
    fi
    if command -v lspci >/dev/null 2>&1; then
        names="$names|$(lspci 2>/dev/null | grep -iE 'vga|3d controller|display controller' | sed 's/^[^:]*:[^:]*: *//' | paste -sd'|' || true)"
    else
        for d in /sys/class/drm/card[0-9]*/device/vendor; do
            [ -r "$d" ] || continue
            vend="$(cat "$d")"
            case "$vend" in 0x10de) names="$names|NVIDIA" ;; 0x1002) names="$names|AMD Radeon" ;; 0x8086) names="$names|Intel" ;; esac
        done
    fi
    gpu_names="$names"
}
variant_from_gpu() {
    case "$gpu_names" in
        *NVIDIA*|*nvidia*) if [ "${driver_major:-0}" -ge 570 ]; then echo cuda
                           elif [ "${driver_major:-0}" -gt 0 ]; then echo vulkan_old_driver
                           else echo vulkan_nodriver; fi ;;
        *AMD*|*Radeon*|*ATI*) echo vulkan ;;
        *Intel*Arc*|*Arc*Graphics*) echo vulkan ;;
        *) echo cpu ;;
    esac
}
llama_tags() {   # tag terbaru dulu (tanpa API GitHub: dibatasi lajunya)
    fetch_text "https://github.com/ggml-org/llama.cpp/releases" | grep -oE 'releases/tag/b[0-9]+' | sed 's#.*/b#b#' | sort -u | sort -t b -k2 -n -r | sed -n '1,8p'
}
llama_assets() { fetch_text "https://github.com/ggml-org/llama.cpp/releases/expanded_assets/$1" | grep -oE 'releases/download/[^/"]+/[^"]+\.tar\.gz' | sed 's#.*/##' | sort -u; }
llama_pick() {   # llama_pick <tag> <varian> <berkas-aset...> -> nama aset (kosong bila tak ada)
    local tag="$1" var="$2" re; shift 2
    case "$var" in
        cpu)    re="^llama-${tag}-bin-ubuntu-${LLAMA_ARCH}\.tar\.gz$" ;;
        vulkan) re="^llama-${tag}-bin-ubuntu-vulkan-${LLAMA_ARCH}\.tar\.gz$" ;;
        cuda)   re="^llama-${tag}-bin-ubuntu-cuda-12\.[0-9]+-${LLAMA_ARCH}\.tar\.gz$" ;;
        cuda13) re="^llama-${tag}-bin-ubuntu-cuda-13\.[0-9]+-${LLAMA_ARCH}\.tar\.gz$" ;;
        rocm)   re="^llama-${tag}-bin-ubuntu-rocm-[0-9.]+-${LLAMA_ARCH}\.tar\.gz$" ;;
    esac
    printf '%s\n' "$@" | grep -E "$re" | sed -n '1p' || true
}

variant="$LLAMA"
if [ "$variant" = auto ]; then
    detect_gpu
    v="$(variant_from_gpu)"
    case "$v" in
        vulkan_old_driver) warn "      Driver NVIDIA ($driver_major) lebih tua dari 570 -> CUDA 12.8 tidak jalan. Memakai varian vulkan (butuh libvulkan1). Perbarui driver untuk CUDA."; v=vulkan ;;
        vulkan_nodriver)   warn "      GPU NVIDIA terdeteksi tapi nvidia-smi tidak ada (driver belum terpasang?). Memakai varian cpu. Setelah driver terpasang: ./setup.sh --llama cuda --force"; v=cpu ;;
    esac
    variant="$v"
    say "[2/6] GPU terdeteksi: ${gpu_names#|}  ->  llama-server varian: $variant  (ubah dengan --llama cpu|vulkan|cuda|rocm)"
else
    say "[2/6] llama-server varian: $variant (dipilih manual)"
fi
[ "$ARCH" = aarch64 ] && case "$variant" in cuda|rocm) die "varian $variant tidak tersedia untuk aarch64 (pakai cpu atau vulkan; cuda13 hanya untuk aarch64)." ;; esac

mark="$LLAMA_DIR/VERSION.txt"
if [ -x "$LLAMA_DIR/llama-server" ] && [ "$FORCE" = 0 ] && [ -f "$mark" ] && grep -qx "variant=$variant" "$mark" \
   && { [ -z "$LLAMA_TAG" ] || grep -qx "tag=$LLAMA_TAG" "$mark"; }; then
    say "      llama-server sudah ada ($(tr '\n' ' ' < "$mark"))."
else
    if [ -n "$LLAMA_TAG" ]; then tags="$LLAMA_TAG"; else tags="$(llama_tags)"; fi
    [ -n "$tags" ] || die "daftar rilis llama.cpp tidak terbaca (periksa internet). Atau isi --llama-tag bNNNN."
    pick=""; pick_tag=""; cudart=""
    for t in $tags; do
        mapfile -t assets < <(llama_assets "$t")
        a="$(llama_pick "$t" "$variant" ${assets[@]+"${assets[@]}"})"
        [ -n "$a" ] || continue
        c=""
        case "$variant" in cuda|cuda13)
            c="cudart-$a"                                       # cudart-llama-<tag>-bin-ubuntu-cuda-12.8-x64.tar.gz
            printf '%s\n' "${assets[@]}" | grep -qx "$c" || continue   # CUDA butuh tarball cudart; rilis yang belum lengkap dilewati
        esac
        pick="$a"; pick_tag="$t"; cudart="$c"; break
    done
    [ -n "$pick" ] || die "tidak ada berkas llama.cpp varian '$variant' untuk Linux $ARCH di rilis yang diperiksa ($(echo $tags | tr '\n' ' ')). Coba varian lain (--llama cpu) atau --llama-tag."
    say "      Mengunduh $pick (rilis $pick_tag)..."
    rm -rf "$LLAMA_DIR"; mkdir -p "$LLAMA_DIR"
    fetch "https://github.com/ggml-org/llama.cpp/releases/download/$pick_tag/$pick" "$TMP/$pick"
    tar -xzf "$TMP/$pick" -C "$LLAMA_DIR" --strip-components=1          # tarball punya folder induk llama-bNNNN/
    rm -f "$TMP/$pick"
    if [ -n "$cudart" ]; then
        say "      Mengunduh $cudart (~0,9 GB) ..."
        fetch "https://github.com/ggml-org/llama.cpp/releases/download/$pick_tag/$cudart" "$TMP/$cudart"
        tar -xzf "$TMP/$cudart" -C "$LLAMA_DIR" --strip-components=1    # libcudart/libcublas/libcublasLt masuk ke folder yang sama
        rm -f "$TMP/$cudart"
    fi
    [ -x "$LLAMA_DIR/llama-server" ] || die "llama-server tidak ada di dalam $pick"
    printf 'variant=%s\ntag=%s\nasset=%s\n' "$variant" "$pick_tag" "$pick" > "$mark"
fi
case "$variant" in
    vulkan) ldconfig -p 2>/dev/null | grep -q libvulkan.so.1 || warn "      PERINGATAN: libvulkan.so.1 tidak ditemukan. Pasang: sudo apt install libvulkan1 mesa-vulkan-drivers (AMD/Intel) atau driver NVIDIA." ;;
esac
# pemeriksaan pustaka yang kurang (libgomp, libstdc++, ...)
miss="$(LD_LIBRARY_PATH="$LLAMA_DIR" ldd "$LLAMA_DIR/llama-server" 2>/dev/null | grep 'not found' | awk '{print $1}' | sort -u | tr '\n' ' ' || true)"
[ -z "$miss" ] || warn "      PERINGATAN: llama-server butuh pustaka sistem yang belum ada: $miss (Ubuntu: sudo apt install libgomp1 libstdc++6; CUDA/ROCm/Vulkan: driver GPU)."

# ---------- 3) Applio (kode saja) ----------
[ "$FORCE" = 1 ] && rm -rf "$APPLIO"
if [ ! -f "$APPLIO/core.py" ]; then
    say "[3/6] Mengunduh kode Applio ($APPLIO_REF)..."
    fetch "https://codeload.github.com/IAHispano/Applio/tar.gz/$APPLIO_REF" "$TMP/applio.tgz"
    rm -rf "$TMP/applio_x"; mkdir -p "$TMP/applio_x"
    tar -xzf "$TMP/applio.tgz" -C "$TMP/applio_x"
    top="$(find "$TMP/applio_x" -mindepth 1 -maxdepth 1 -type d | sed -n '1p')"
    [ -n "$top" ] && [ -f "$top/core.py" ] || die "unduhan Applio tidak berisi core.py (--applio-ref '$APPLIO_REF' salah?)."
    rm -rf "$APPLIO"; mv "$top" "$APPLIO"
    rm -rf "$TMP/applio.tgz" "$TMP/applio_x"
else
    say "[3/6] Applio sudah ada."
fi

# ---------- 4) venv Python 3.12 + paket ekspor ----------
[ "$FORCE" = 1 ] && rm -rf "$VENV"
VPY="$VENV/bin/python"
export_ok="$VENV/.export_ok_v1"
if [ ! -x "$VPY" ]; then
    say "[4/6] Membuat Python 3.12 khusus suara..."
    "$UV" venv --python 3.12 "$VENV"
fi
if [ ! -f "$export_ok" ]; then
    say "[4/6] Memasang paket ekspor (torch CPU, transformers, librosa, dll.; beberapa menit)..."
    # Buang yang tak dipakai ekspor ONNX: onnxruntime-gpu + nvidia-* (GB), server, tensorboard, dll.
    deny='^(onnxruntime|nvidia-|tensorboard|matplotlib|edge-tts|fastapi|uvicorn|websockets|sounddevice|webrtcvad|beautifulsoup4|psutil)'
    req="$VOICE/requirements-export.txt"
    grep -vE '^[[:space:]]*(#|$)' "$APPLIO/requirements-engine.txt" | grep -ivE "$deny" > "$req"
    printf 'onnxruntime\nonnxconverter-common\n' >> "$req"
    if [ "$ARCH" = x86_64 ]; then
        # Di Linux, torch dari PyPI menarik paket CUDA berukuran GB. Pin ke varian "+cpu" (hanya ada di indeks PyTorch CPU) -> pasti CPU.
        sed -i -E 's/^(torch|torchaudio)==([0-9][0-9.]*)[[:space:]]*$/\1==\2+cpu/' "$req"
    fi
    "$UV" pip install --python "$VPY" -r "$req" --extra-index-url https://download.pytorch.org/whl/cpu --index-strategy unsafe-best-match
    if ls -d "$VENV"/lib/python3.*/site-packages/nvidia* >/dev/null 2>&1; then
        die "paket CUDA (nvidia-*) ikut terpasang di venv suara: torch yang terpasang bukan varian CPU. Hapus deps/voice/venv lalu ulangi (periksa akses ke download.pytorch.org)."
    fi
    touch "$export_ok"
else
    say "[4/6] Paket ekspor sudah terpasang."
fi

# ---------- 5) Piper ----------
if [ ! -f "$PIPER_DIR/$PIPER_VOICE.onnx" ]; then
    say "[5/6] Memasang Piper + suara $PIPER_VOICE ..."
    "$UV" pip install --python "$VPY" --no-deps piper-tts
    "$UV" pip install --python "$VPY" pathvalidate
    "$VPY" -m piper.download_voices "$PIPER_VOICE" --download-dir "$PIPER_DIR" || true
    if [ ! -f "$PIPER_DIR/$PIPER_VOICE.onnx" ]; then
        say "Suara '$PIPER_VOICE' tidak ditemukan. Daftar suara Piper (id_/ms_):"
        "$VPY" -m piper.download_voices 2>&1 | grep -E 'id_|ms_' || true
        die "pilih nama suara dari daftar, lalu jalankan: ./setup.sh --piper-voice <nama>"
    fi
else
    say "[5/6] Suara Piper $PIPER_VOICE sudah ada."
fi

# ---------- 6) model pendukung RVC ----------
need_files=("rvc/models/embedders/contentvec/pytorch_model.bin" "rvc/models/predictors/rmvpe.pt" "rvc/models/predictors/swift.onnx")
missing=0; for f in "${need_files[@]}"; do [ -f "$APPLIO/$f" ] || missing=1; done
if [ "$missing" = 1 ]; then
    say "[6/6] Mengunduh model pendukung RVC (~1 GB)..."
    ( cd "$APPLIO" && "$VPY" -c "from rvc.lib.tools.prerequisites_download import prequisites_download_pipeline as p; p(False, True, False)" )
    for f in "${need_files[@]}"; do [ -f "$APPLIO/$f" ] || die "model pendukung masih kurang setelah unduh: $f"; done
else
    say "[6/6] Model pendukung RVC sudah ada."
fi

{
    echo "setup: $(date '+%Y-%m-%d %H:%M')"
    echo "platform: linux $ARCH"
    echo "llama.cpp: $(tr '\n' ' ' < "$mark")"
    echo "Applio ref: $APPLIO_REF"
    echo "Piper voice: $PIPER_VOICE"
} > "$DEPS/VERSIONS.txt"
say ""
say "Bahan build siap di $DEPS"

if [ "$SETUP_ONLY" = 1 ]; then say "Selesai (--setup-only). Build: ./build/build.sh"; exit 0; fi

say ""
say "== Build =="
exec bash "$PKG/build/build.sh" --llm "$DEPS" ${BUILD_ARGS[@]+"${BUILD_ARGS[@]}"}
