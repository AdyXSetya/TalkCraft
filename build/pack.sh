#!/usr/bin/env bash
# pack.sh - merakit PAKET SEBAR yang bersih dari dist/TalkCraft (hasil build.sh). Padanan Linux dari pack.ps1.
# Prinsip: paket = MESIN saja. Model (LLM, suara RVC) adalah DATA milik pengguna: tidak ikut, diimpor dari luar.
# Ikut: runtime, app, lang, models/rvc (embedder), models/tts (piper), tools/ (alat impor .pth -> ONNX; default IKUT supaya offline penuh).
# Tidak ikut: data/ (log, settings), models/llm, models/voices (kecuali diminta lewat --llms / --include-voices).
# Hasilnya folder siap-pakai + (opsional) arsip + SHA256SUMS.txt.
#
# CATATAN: paket mengikuti varian llama.cpp hasil build (cpu / cuda / ...). Paket CUDA tidak jalan di PC tanpa NVIDIA
# (llama.cpp jatuh ke CPU bila memungkinkan, tetapi ukurannya besar). Buat paket terpisah per varian bila perlu.
#
# Pakai (dari folder proyek):
#   ./build/pack.sh                       # folder dist/TalkCraft-paket (mesin + tools, tanpa model)
#   ./build/pack.sh --tar                 # + arsip .tar.gz (menjaga izin eksekusi & symlink; disarankan di Linux)
#   ./build/pack.sh --zip                 # + arsip .zip (zip -y: symlink dijaga)
#   ./build/pack.sh --no-tools --tar      # tanpa alat impor suara (hemat ~1 GB)
#   ./build/pack.sh --llms e4b_a.Q4_K_M   # (opsional) bundel satu/lebih model LLM
#
#   --src DIR          folder hasil build (default dist/TalkCraft)
#   --dest DIR         folder paket (default dist/TalkCraft-paket)
#   --llms a,b         nama folder di models/llm yang ikut dibundel (pisah koma). Kosong = TIDAK ADA model LLM.
#   --no-tools         buang tools/ (alat impor suara). Default: tools/ ikut.
#   --include-voices   sertakan model suara RVC. HANYA kalau kamu punya hak/izin atas suaranya.
#   --tar | --zip      buat juga arsip (boleh dua-duanya)
#   --no-hash          lewati SHA256SUMS.txt (hashing GGUF besar memakan waktu)
#   --version TEKS     teks versi di berkas VERSION (default: VERSION proyek + tanggal pak)

set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SRC=""; DEST=""; LLMS=""; NO_TOOLS=0; INC_VOICES=0; DO_TAR=0; DO_ZIP=0; NO_HASH=0; VERSION_TXT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --src) SRC="$2"; shift 2 ;;
        --dest) DEST="$2"; shift 2 ;;
        --llms) LLMS="$2"; shift 2 ;;
        --no-tools) NO_TOOLS=1; shift ;;
        --include-voices) INC_VOICES=1; shift ;;
        --tar) DO_TAR=1; shift ;;
        --zip) DO_ZIP=1; shift ;;
        --no-hash) NO_HASH=1; shift ;;
        --version) VERSION_TXT="$2"; shift 2 ;;
        -h|--help) sed -n '2,29p' "$0"; exit 0 ;;
        *) die "opsi tidak dikenal: $1 (lihat ./build/pack.sh --help)" ;;
    esac
done

[ -n "$SRC" ]  || SRC="$PKG/dist/TalkCraft"
[ -n "$DEST" ] || DEST="$PKG/dist/TalkCraft-paket"
[ -f "$SRC/start.sh" ] || die "hasil build tidak ditemukan di $SRC. Jalankan ./setup.sh (atau ./build/build.sh) dulu."
SRC="$(cd "$SRC" && pwd)"
mkdir -p "$(dirname "$DEST")"; DEST="$(cd "$(dirname "$DEST")" && pwd)/$(basename "$DEST")"
[ "$DEST" != "$SRC" ] || die "--dest tidak boleh sama dengan --src."
case "$DEST/" in "$SRC"/*) die "--dest tidak boleh berada di dalam --src." ;; esac
need tar "Pasang: sudo apt install tar"
need sha256sum "Pasang: sudo apt install coreutils"
[ "$DO_ZIP" = 0 ] || need zip "Pasang: sudo apt install zip"

# python untuk menyunting config.json: python runtime hasil build (selalu ada), cadangan python3 sistem
PY="$(py_bin "$SRC/runtime/python")"
[ -x "$PY" ] || PY="$(command -v python3 || true)"
[ -n "$PY" ] || die "tidak ada python untuk menyunting config.json."

if [ -z "$VERSION_TXT" ]; then
    base="$(head -1 "$PKG/VERSION" 2>/dev/null | tr -d '\r' || true)"
    VERSION_TXT="${base:+$base | }pak $(date '+%Y-%m-%d %H:%M')"
fi

# ---------- varian llama.cpp (supaya label paket jujur) ----------
LLAMA_VARIANT="cpu"
if   ls "$SRC"/runtime/llama/libggml-cuda.so*   >/dev/null 2>&1; then LLAMA_VARIANT="cuda"
elif ls "$SRC"/runtime/llama/libggml-vulkan.so* >/dev/null 2>&1; then LLAMA_VARIANT="vulkan"
elif ls "$SRC"/runtime/llama/libggml-hip.so*    >/dev/null 2>&1; then LLAMA_VARIANT="rocm"
fi

# ---------- model LLM yang dipilih ----------
KEEP=()
if [ -n "$LLMS" ]; then
    IFS=',' read -r -a want <<< "$LLMS"
    for n in "${want[@]}"; do
        n="$(printf '%s' "$n" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [ -n "$n" ] || continue
        [ -d "$SRC/models/llm/$n" ] || die "model tidak ada di models/llm: $n. Yang ada: $(ls "$SRC/models/llm" 2>/dev/null | tr '\n' ' ')"
        KEEP+=("$n")
    done
fi

# ---------- salin ----------
say "Menyalin ke $DEST ..."
rm -rf "$DEST"; mkdir -p "$DEST"
EXC=(--anchored --exclude=./data --exclude=./models/llm --exclude=./models/voices)
[ "$NO_TOOLS" = 0 ] || EXC+=(--exclude=./tools)
EXC+=(--no-anchored --exclude=__pycache__ --exclude='*.pyc' --exclude='*.part' --exclude='*.tmp')
[ "${#KEEP[@]}" -gt 0 ] || EXC+=(--exclude='*.gguf')
# tar-ke-tar: izin eksekusi dan symlink relatif (python standalone) tetap utuh
tar -C "$SRC" -cf - "${EXC[@]}" . | tar -C "$DEST" -xf -

# model LLM terpilih dan suara (dereferensi symlink: isinya yang dibawa, bukan tautannya)
mkdir -p "$DEST/models/llm" "$DEST/models/voices" "$DEST/models/tts" "$DEST/data"
for n in "${KEEP[@]+"${KEEP[@]}"}"; do
    cp -aL "$SRC/models/llm/$n" "$DEST/models/llm/$n"
done
if [ "$INC_VOICES" = 1 ] && [ -d "$SRC/models/voices" ]; then
    cp -aL "$SRC/models/voices/." "$DEST/models/voices/"
fi

# ---------- segarkan kode aplikasi + bahasa dari folder proyek ----------
# Kode (app/*.py, app/web), lang/ dan skrip start selalu diambil dari proyek, jadi paket tidak membawa UI/server lama
# walau build.sh belum dijalankan ulang setelah proyek diperbarui.
mkdir -p "$DEST/app/web" "$DEST/lang"
rm -f "$DEST"/app/*.py "$DEST"/lang/*      # buang sisa lama; hanya kode proyek yang ikut
cp -f "$PKG"/app/*.py "$DEST/app/"
cp -f "$PKG/app/web/realtime_input.html" "$DEST/app/web/"
rm -rf "$DEST/app/web/vrm" "$DEST/app/web/vendor" "$DEST/app/web/bg"; cp -r "$PKG/app/web/vrm" "$PKG/app/web/vendor" "$PKG/app/web/bg" "$DEST/app/web/"   # avatar VRM + three.js lokal
cp -f "$PKG"/lang/* "$DEST/lang/"
cp -f "$PKG/start.sh" "$DEST/start.sh"; chmod +x "$DEST/start.sh"

# ---------- README penjelas folder kosong ----------
if [ "$INC_VOICES" = 0 ]; then
cat > "$DEST/models/voices/README.md" <<'EOF'
# Model suara (RVC)

Folder ini sengaja kosong. Model suara RVC tidak disertakan (hak/lisensi suara ada pada pemiliknya).

- Cara termudah: tombol **＋ Tambah suara** di aplikasi (pilih berkas `.pth` + `.index`; dikonversi otomatis ke ONNX).
- Manual: taruh folder `<nama>/voice.onnx` + `meta.json` (+ `index.npy`) di sini, lalu tekan tombol refresh.
- Model di folder lain: tombol **📁** di aplikasi memilih folder mana pun.
EOF
fi
if [ "${#KEEP[@]}" -eq 0 ]; then
cat > "$DEST/models/llm/README.md" <<'EOF'
# Model LLM

Folder ini sengaja kosong. Model LLM tidak dibundel; kamu bebas memakai model sendiri (format GGUF).

- Buat folder `<nama>/` berisi `model.gguf` (+ `mmproj.gguf` bila mau input audio/gambar), atau taruh `.gguf` lepas di sini.
- Pilih modelnya dari dropdown di aplikasi.
- Model di folder lain: tombol **📁** di aplikasi memilih folder mana pun.
EOF
fi
cat > "$DEST/models/tts/README.md" <<'EOF'
# TTS dasar (Piper)

Suara dasar yang kemudian diubah RVC. Bahasa ditentukan model Piper yang dipakai, jadi bebas bahasa apa pun.

- Setiap model = 2 berkas: `<nama>.onnx` + `<nama>.onnx.json` (mis. `en_US-lessac-medium.onnx` dan `.onnx.json`-nya).
- Daftar model Piper (banyak bahasa): https://huggingface.co/rhasspy/piper-voices
- Taruh di folder ini lalu tekan tombol refresh, atau pakai tombol **📁** di aplikasi untuk memilih folder lain.
- Pilih dari dropdown TTS di kartu Suara keluar.
EOF

# ---------- config: tanpa pilihan/jalur pribadi ----------
FIRST="${KEEP[0]-}"
if [ -f "$DEST/config.json" ]; then
    "$PY" - "$DEST/config.json" "$FIRST" <<'PYEOF'
import json, sys
p, first = sys.argv[1], sys.argv[2]
with open(p, encoding="utf-8") as f:
    cfg = json.load(f)
cfg.setdefault("llm", {})["default_model"] = first
cfg.setdefault("voice", {})["default_voice"] = ""
with open(p, "w", encoding="utf-8") as f:
    json.dump(cfg, f, ensure_ascii=False, indent=2)
    f.write("\n")
PYEOF
fi
printf 'TalkCraft %s | llama: %s\n' "$VERSION_TXT" "$LLAMA_VARIANT" > "$DEST/VERSION"

# ---------- pemeriksaan ----------
BAD=()
# model suara hanya dicari di models/ dan tools/applio. JANGAN periksa seluruh tools/python: Python sendiri membawa .pth sah.
if [ "$INC_VOICES" = 0 ]; then
    for d in "$DEST/models" "$DEST/tools/applio"; do
        [ -d "$d" ] || continue
        while IFS= read -r f; do BAD+=("$f"); done < <(find "$d" \( -name '*.pth' -o -name '*.index' -o -name 'voice.onnx' -o -name 'index.npy' \) \( -type f -o -type l \) 2>/dev/null)
    done
fi
if [ "${#KEEP[@]}" -eq 0 ]; then
    while IFS= read -r f; do BAD+=("$f"); done < <(find "$DEST" -name '*.gguf' 2>/dev/null)
fi
[ -e "$DEST/data/browser" ] && BAD+=("$DEST/data/browser")
# symlink yang keluar dari paket / rusak = paket tidak bisa dipindah
while IFS= read -r l; do
    t="$(readlink "$l")"
    case "$t" in
        /*) BAD+=("symlink absolut: $l -> $t") ;;
        *)  [ -e "$l" ] || BAD+=("symlink rusak: $l -> $t") ;;
    esac
done < <(find "$DEST" -type l 2>/dev/null)
[ "${#BAD[@]}" -eq 0 ] || die "paket tidak bersih, ada: $(printf '%s; ' "${BAD[@]}")"

MUST=(start.sh config.json app/launcher.py app/server.py app/llm_manager.py app/voice_import.py app/rvc_onnx.py app/platform_util.py
      app/web/realtime_input.html app/web/vrm/vrm-avatar.js app/web/vrm/lipsync.js app/web/vendor/three.module.min.js lang/en.json lang/id.json models/rvc/contentvec.onnx models/rvc/swift.onnx runtime/llama/llama-server)
GONE=()
for m in "${MUST[@]}"; do [ -e "$DEST/$m" ] || GONE+=("$m"); done
[ -x "$(py_bin "$DEST/runtime/python")" ] || GONE+=("runtime/python/bin/python3")
[ -x "$DEST/start.sh" ] || GONE+=("start.sh (izin eksekusi)")
if [ "$NO_TOOLS" = 0 ]; then
    [ -x "$(py_bin "$DEST/tools/python")" ] || GONE+=("tools/python/bin/python3")
    [ -f "$(py_site "$DEST/tools/python")/.tools_ok_v3" ] || GONE+=("tools/.../site-packages/.tools_ok_v3 (alat impor belum selesai dirakit)")
fi
[ "${#GONE[@]}" -eq 0 ] || die "berkas wajib hilang dari paket: $(printf '%s, ' "${GONE[@]}")"

# ---------- checksum ----------
if [ "$NO_HASH" = 0 ]; then
    say "Menghitung SHA256 (GGUF besar: sabar)..."
    ( cd "$DEST" && find . -type f ! -name SHA256SUMS.txt -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sed 's#  \./#  #' > SHA256SUMS.txt )
fi

# ---------- arsip ----------
ARCHIVES=()
if [ "$DO_TAR" = 1 ]; then
    out="$DEST.tar.gz"; rm -f "$out"
    say "Membuat $out (GGUF/ONNX hampir tidak bisa dikompres, jadi level rendah)..."
    if command -v pigz >/dev/null 2>&1; then comp=(pigz -1); else comp=(gzip -1); fi
    tar -C "$(dirname "$DEST")" -cf - "$(basename "$DEST")" | "${comp[@]}" > "$out"
    ARCHIVES+=("$out")
fi
if [ "$DO_ZIP" = 1 ]; then
    out="$DEST.zip"; rm -f "$out"
    say "Membuat $out ..."
    ( cd "$(dirname "$DEST")" && zip -qry -1 "$out" "$(basename "$DEST")" )
    ARCHIVES+=("$out")
fi

say ""
say "PAKET SIAP: $DEST ($(size_of "$DEST"))   [llama.cpp: $LLAMA_VARIANT]"
say "  runtime : $(size_of "$DEST/runtime")"
say "  models  : $(size_of "$DEST/models")"
for d in "$DEST"/models/llm/*/; do [ -d "$d" ] && say "    llm/$(basename "$d") : $(size_of "$d")"; done
say "  app     : $(size_of "$DEST/app")"
[ "$NO_TOOLS" = 1 ] || say "  tools   : $(size_of "$DEST/tools")"
for a in "${ARCHIVES[@]+"${ARCHIVES[@]}"}"; do say "  arsip   : $a ($(size_of "$a"))"; done
if [ "$INC_VOICES" = 1 ]; then warn "!!! Model suara ikut disertakan. Pastikan kamu berhak membagikannya."
else say "Model suara TIDAK disertakan (pengguna menaruh/menambah sendiri)."; fi
[ "${#KEEP[@]}" -gt 0 ] || say "Model LLM TIDAK disertakan: pengguna mengimpor sendiri (models/llm atau tombol 📁)."
case "$LLAMA_VARIANT" in
    cpu|cuda) : ;;
    *) warn "Varian llama.cpp '$LLAMA_VARIANT' BELUM diuji (yang teruji: cpu dan cuda di WSL2)." ;;
esac
say "Pakai: ./start.sh   (di WSL tambahkan --no-browser, lalu buka http://127.0.0.1:8081)"
