#!/usr/bin/env bash
# build.sh - rakit folder portabel dist/TalkCraft (Linux). Padanan Linux dari build.ps1; hasilnya dijalankan dengan start.sh.
# Butuh internet hanya di sini (Python standalone + paket pip). Hasilnya jalan offline.
#
# Pakai (dari folder proyek):
#   ./setup.sh                                  # cara biasa: siapkan deps/ lalu panggil skrip ini
#   ./build/build.sh                            # hanya build, memakai deps/ yang sudah disiapkan
#   ./build/build.sh --gguf ~/model/x.gguf      # bundel satu model LLM
#   ./build/build.sh --voices ~/voices          # folder .pth/.index: diekspor ke ONNX
#
# Hanya engine ONNX (tanpa torch di aplikasi). Engine torch lama (Applio + torch) hanya ada di Windows.
#
#   --llm DIR           folder bahan build (default deps/, disiapkan setup.sh: llama.cpp/, voice/applio, voice/venv, voice/piper)
#   --gguf FILE         file GGUF yang dipakai (kosong = .gguf terbaru di --llm yang bukan bf16; tidak ada = tanpa model)
#   --mmproj FILE       file mmproj .gguf (input audio/gambar). Kosong = dicari otomatis di --llm. --no-mmproj untuk mematikan
#   --voices DIR        folder model RVC (.pth/.index): diekspor ke ONNX. Kosong = otomatis cari .pth di <out>/models/voices dan <llm>/voice/models
#   --out DIR           folder hasil (default dist/TalkCraft)
#   --piper-voice NAMA  suara Piper (default id_ID-news_tts-medium)
#   --python-version V  Python standalone (default 3.12)
#   --ort cpu|cuda      onnxruntime untuk suara: cpu (default, aman) | cuda = onnxruntime-gpu + paket nvidia-* (EKSPERIMENTAL, belum diuji)
#   --export-python P   python yang punya torch+transformers untuk ekspor (default <llm>/voice/venv/bin/python)
#   --ngl N / --ctx N   patok layer GPU / ukuran konteks LLM di config.json
#   --centers N / --fp16  opsi ekspor suara
#   --skip-test         lewati uji RVC otomatis
#   --no-tools          lewati alat impor suara (tools/, +~1 GB; hanya untuk tombol "Tambah suara")
#   --force             timpa config.json hasil build dan pasang ulang paket

set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

LLM=""; GGUF=""; MMPROJ=""; NO_MMPROJ=0; VOICES=""; OUT=""; PIPER_VOICE="id_ID-news_tts-medium"; PYVER="3.12"
ORT="cpu"; EXPORT_PYTHON=""; NGL=0; CTX=0; CENTERS=20000; FP16=0; SKIP_TEST=0; NO_TOOLS=0; FORCE=0
while [ $# -gt 0 ]; do
    case "$1" in
        --llm) LLM="$2"; shift 2 ;;            --gguf) GGUF="$2"; shift 2 ;;
        --mmproj) MMPROJ="$2"; shift 2 ;;      --no-mmproj) NO_MMPROJ=1; shift ;;
        --voices) VOICES="$2"; shift 2 ;;      --out) OUT="$2"; shift 2 ;;
        --piper-voice) PIPER_VOICE="$2"; shift 2 ;;
        --python-version) PYVER="$2"; shift 2 ;;
        --ort) ORT="$2"; shift 2 ;;            --export-python) EXPORT_PYTHON="$2"; shift 2 ;;
        --ngl) NGL="$2"; shift 2 ;;            --ctx) CTX="$2"; shift 2 ;;
        --centers) CENTERS="$2"; shift 2 ;;    --fp16) FP16=1; shift ;;
        --skip-test) SKIP_TEST=1; shift ;;     --no-tools) NO_TOOLS=1; shift ;;
        --force) FORCE=1; shift ;;
        -h|--help) sed -n '2,29p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "opsi tidak dikenal: $1 (lihat ./build/build.sh --help)" ;;
    esac
done
case "$ORT" in cpu|cuda) ;; *) die "--ort harus cpu atau cuda" ;; esac

[ -n "$OUT" ] || OUT="$PKG/dist/TalkCraft"
[ -n "$LLM" ] || LLM="$PKG/deps"
[ -d "$LLM" ] || die "folder bahan build tidak ada: $LLM. Jalankan ./setup.sh dulu (atau isi --llm <folder>)."
LLM="$(cd "$LLM" && pwd)"; DEPS="$LLM"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
BUILD_TMP="$PKG/build/_tmp"
RT="$OUT/runtime"; PYDIR="$RT/python"; LLAMA_OUT="$RT/llama"; APP_OUT="$OUT/app"; MODELS="$OUT/models"
mkdir -p "$BUILD_TMP" "$LLAMA_OUT" "$APP_OUT/web" "$MODELS/llm" "$MODELS/tts" "$MODELS/voices" "$MODELS/rvc" "$OUT/data"
require_uv

# ---------- sumber ----------
APPLIO_SRC="$LLM/voice/applio"; PIPER_SRC="$LLM/voice/piper"
[ -f "$APPLIO_SRC/core.py" ] || die "Applio tidak ada di $APPLIO_SRC (jalankan ./setup.sh dulu)."
LLAMA_BIN="$(find "$LLM/llama.cpp" -type f -name llama-server 2>/dev/null | sed -n '1p')"
[ -n "$LLAMA_BIN" ] || die "llama-server tidak ada di $LLM/llama.cpp (jalankan ./setup.sh dulu)."
LLAMA_SRC_DIR="$(dirname "$LLAMA_BIN")"

if [ -z "$GGUF" ]; then
    GGUF="$(ls -t "$LLM"/*.gguf 2>/dev/null | grep -viE 'bf16|mmproj' | sed -n '1p' || true)"
fi
if [ -n "$GGUF" ]; then
    [ -f "$GGUF" ] || die "GGUF tidak ada: $GGUF"
    GGUF="$(cd "$(dirname "$GGUF")" && pwd)/$(basename "$GGUF")"; say "GGUF: $GGUF"
else
    say "GGUF: (tidak ada; model LLM diimpor sendiri dari UI atau models/llm)"; NO_MMPROJ=1
fi
if [ -z "$MMPROJ" ] && [ "$NO_MMPROJ" = 0 ]; then
    base="$(basename "$GGUF" .gguf)"; base="${base%%.*}"
    MMPROJ="$(ls -t "$LLM"/*mmproj*.gguf 2>/dev/null | grep -F "/$base" | sed -n '1p' || true)"
    [ -n "$MMPROJ" ] || MMPROJ="$(ls -t "$LLM"/*mmproj*.gguf 2>/dev/null | sed -n '1p' || true)"
fi
[ "$NO_MMPROJ" = 1 ] && MMPROJ=""
if [ -n "$MMPROJ" ]; then [ -f "$MMPROJ" ] || die "mmproj tidak ada: $MMPROJ"; say "MMPROJ: $MMPROJ"; else say "MMPROJ: (tidak ada, input audio nonaktif)"; fi

# ---------- 1) Python standalone ----------
say "[1/8] Menyiapkan Python $PYVER standalone (uv)..."
if [ "$FORCE" = 1 ] && [ -d "$PYDIR" ]; then rm -rf "$PYDIR"; fi
python_standalone "$PYVER" "$PYDIR" "$LLM/pythons"
PY="$(py_bin "$PYDIR")"; SITE="$(py_site "$PYDIR")"
mkdir -p "$SITE"
"$PY" -c "import sys; print('      Python', sys.version.split()[0], '|', sys.prefix)"

# ---------- 2) dependensi ----------
say "[2/8] Memeriksa dependensi..."
# Sisa build lain (torch, nvidia, onnxruntime-gpu yang bentrok) -> site-packages dibuang dan dipasang ulang bersih.
stale=""
for p in torch torchaudio nvidia numba llvmlite librosa scipy sklearn matplotlib transformers faiss gradio; do
    [ -e "$SITE/$p" ] && stale="$stale $p"
done
if [ -n "$stale" ]; then
    say "      Sisa build lama terdeteksi di runtime/python ($stale ) -> site-packages dibuang dan dipasang ulang bersih."
    find "$SITE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
fi
marker="$SITE/.deps_ok_onnx_$ORT"
# ganti varian onnxruntime (cpu <-> cuda): bersihkan dulu
other="$(ls "$SITE"/.deps_ok_onnx_* 2>/dev/null | grep -v "_$ORT\$" || true)"
if [ -n "$other" ]; then say "      Varian onnxruntime berubah -> pasang ulang."; find "$SITE" -mindepth 1 -maxdepth 1 -exec rm -rf {} +; fi
if [ "$FORCE" = 1 ]; then rm -f "$marker"; fi
if [ ! -f "$marker" ]; then
    if [ "$ORT" = cuda ]; then
        say "      Memasang dependensi ringan (onnxruntime-gpu + pustaka CUDA, numpy, soxr, piper)  [EKSPERIMENTAL]..."
        "$UV" pip install --python "$PY" --target "$SITE" numpy soxr "onnxruntime-gpu[cuda,cudnn]"
    else
        say "      Memasang dependensi ringan (onnxruntime, numpy, soxr, piper)..."
        "$UV" pip install --python "$PY" --target "$SITE" numpy soxr onnxruntime
    fi
    "$UV" pip install --python "$PY" --target "$SITE" --no-deps piper-tts
    touch "$marker"
else
    say "      Dependensi sudah terpasang (pakai --force untuk ulang)."
fi

# ---------- 3) Applio ----------
say "[3/8] (engine onnx: Applio tidak disalin ke paket)"
rm -rf "$APP_OUT/applio"

# ---------- 4) llama-server ----------
say "[4/8] Menyalin llama-server..."
find "$LLAMA_OUT" -mindepth 1 -maxdepth 1 -exec rm -rf {} +
cp -a "$LLAMA_BIN" "$LLAMA_OUT/"
find "$LLAMA_SRC_DIR" -maxdepth 1 \( -type f -o -type l \) -name '*.so*' -exec cp -a {} "$LLAMA_OUT/" \;
[ -f "$LLAMA_SRC_DIR/LICENSE" ] && cp -a "$LLAMA_SRC_DIR/LICENSE" "$LLAMA_OUT/" || true
chmod +x "$LLAMA_OUT/llama-server"

# ---------- 5) model ----------
say "[5/8] Menyalin model..."
mname=""
if [ -n "$GGUF" ]; then
    mname="$(basename "$GGUF" .gguf)"
    mdir="$MODELS/llm/$mname"; mkdir -p "$mdir"
    cp "$GGUF" "$mdir/model.gguf"
    if [ -n "$MMPROJ" ]; then cp "$MMPROJ" "$mdir/mmproj.gguf"; else rm -f "$mdir/mmproj.gguf"; fi
    for old in model.gguf mmproj.gguf; do [ -f "$MODELS/llm/$old" ] && { rm -f "$MODELS/llm/$old"; say "      susunan lama dihapus: llm/$old (sekarang di llm/$mname/)"; }; done
else
    say "      (tanpa model LLM: impor sendiri lewat UI atau taruh di models/llm)"
fi
if [ -f "$PIPER_SRC/$PIPER_VOICE.onnx" ]; then
    cp "$PIPER_SRC/$PIPER_VOICE.onnx" "$MODELS/tts/"
    [ -f "$PIPER_SRC/$PIPER_VOICE.onnx.json" ] && cp "$PIPER_SRC/$PIPER_VOICE.onnx.json" "$MODELS/tts/"
elif [ ! -f "$MODELS/tts/$PIPER_VOICE.onnx" ]; then
    "$PY" -m piper.download_voices "$PIPER_VOICE" --download-dir "$MODELS/tts" || die "suara Piper '$PIPER_VOICE' gagal diunduh."
fi

# ekspor ONNX: pakai python SUARA (torch+transformers cocok dgn Applio). Hanya dicari bila memang ada yang perlu diekspor.
EXP="$PKG/build/export_rvc_onnx.py"; RVC_OUT="$MODELS/rvc"; EXP_FLAGS=(); [ "$FP16" = 1 ] && EXP_FLAGS=(--fp16)
EXPPY=""
resolve_export_python() {
    [ -n "$EXPPY" ] && return 0
    EXPPY="$EXPORT_PYTHON"
    if [ -z "$EXPPY" ]; then for c in voice/venv voice/applio/venv; do [ -x "$LLM/$c/bin/python" ] && { EXPPY="$LLM/$c/bin/python"; break; }; done; fi
    [ -n "$EXPPY" ] && [ -x "$EXPPY" ] || die "python ekspor tidak ketemu (dicari: $LLM/voice/venv). Jalankan ./setup.sh dulu, atau pakai --export-python <python>."
    say "      Python ekspor: $EXPPY"
    py_has "$EXPPY" "torch, transformers" || die "python ekspor ($EXPPY) tidak punya torch+transformers. Itu bukan venv suara; pakai --export-python <llm>/voice/venv/bin/python"
    if ! py_has "$EXPPY" "onnx, onnxruntime"; then
        say "      Memasang onnx + onnxruntime ke venv ekspor..."
        "$UV" pip install --python "$EXPPY" onnx onnxruntime
    fi
}
if [ ! -f "$RVC_OUT/contentvec.onnx" ] || [ ! -f "$RVC_OUT/swift.onnx" ] || [ ! -f "$RVC_OUT/embedder.json" ] || [ "$FORCE" = 1 ]; then
    resolve_export_python
    say "      Ekspor embedder (contentvec) + swift ke ONNX..."
    "$EXPPY" "$EXP" embedder --applio "$APPLIO_SRC" --out "$RVC_OUT" ${EXP_FLAGS[@]+"${EXP_FLAGS[@]}"}
else
    say "      Embedder ONNX sudah ada (pakai --force untuk ekspor ulang)."
fi
src_dirs=()
if [ -n "$VOICES" ]; then [ -d "$VOICES" ] || die "folder suara tidak ada: $VOICES"; src_dirs+=("$(cd "$VOICES" && pwd)")
else for d in "$MODELS/voices" "$LLM/voice/models"; do [ -d "$d" ] && src_dirs+=("$d"); done; fi
declare -A seen=(); exported=0
for sd in ${src_dirs[@]+"${src_dirs[@]}"}; do
    while IFS= read -r -d '' p; do
        stem="$(basename "$p" .pth)"
        [ -n "${seen[$stem]:-}" ] && continue
        seen[$stem]=1
        vo="$MODELS/voices/$stem"
        if [ -f "$vo/voice.onnx" ] && [ "$FORCE" = 0 ]; then say "      Suara $stem sudah diekspor (pakai --force untuk ulang)."; continue; fi
        ix=""
        for cand in "$(dirname "$p")"/*.index; do
            [ -f "$cand" ] || continue
            bn="$(basename "$cand" .index)"
            case "$bn" in *"$stem"*) ix="$cand"; break ;; esac
            case "$stem" in *"$bn"*) ix="$cand"; break ;; esac
        done
        resolve_export_python
        args=("$EXP" voice --applio "$APPLIO_SRC" --pth "$p" --out "$vo" --centers "$CENTERS")
        [ "$FP16" = 1 ] && args+=(--fp16)
        [ -n "$ix" ] && args+=(--index "$ix")
        say "      Ekspor suara: $stem"
        "$EXPPY" "${args[@]}"
        exported=$((exported + 1))
    done < <(find "$sd" -type f -name '*.pth' -print0 2>/dev/null)
done
[ "$exported" -gt 0 ] && say "      PERINGATAN: model suara ikut diekspor. Jangan sebarkan kalau bukan milikmu / tanpa izin pemilik suara."

# ---------- 6) file aplikasi ----------
say "[6/8] Menyalin file aplikasi..."
cp "$PKG"/app/*.py "$APP_OUT/"
cp "$PKG/app/web/realtime_input.html" "$APP_OUT/web/"
rm -rf "$APP_OUT/web/vrm" "$APP_OUT/web/vendor" "$APP_OUT/web/bg"; cp -r "$PKG/app/web/vrm" "$PKG/app/web/vendor" "$PKG/app/web/bg" "$APP_OUT/web/"   # avatar VRM + three.js lokal
mkdir -p "$OUT/lang"
cp "$PKG"/lang/* "$OUT/lang/"                    # en/id bawaan selalu ditimpa; bahasa tambahan pengguna tidak disentuh
install -m 0755 "$PKG/start.sh" "$OUT/start.sh"
[ -d "$PKG/assets/icon" ] && { mkdir -p "$OUT/assets"; cp -r "$PKG/assets/icon" "$OUT/assets/"; }
[ -f "$PKG/buat-shortcut.sh" ] && install -m 0755 "$PKG/buat-shortcut.sh" "$OUT/buat-shortcut.sh" || true
[ -f "$PKG/VERSION" ] && cp "$PKG/VERSION" "$OUT/VERSION" || true

# config.json: baru -> dari template; sudah ada -> hanya default_model disinkronkan + kunci baru ditambahkan
CFG_OUT="$OUT/config.json"
"$PY" - "$PKG/config.json" "$CFG_OUT" "$FORCE" "$mname" "$NGL" "$CTX" "$PIPER_VOICE" <<'PYEOF'
import json, os, sys
tpl_p, out_p, force, mname, ngl, ctx, piper = sys.argv[1:8]
def rd(p):
    with open(p, "r", encoding="utf-8-sig") as f:
        return json.load(f)
tpl = rd(tpl_p)
if force == "1" or not os.path.exists(out_p):
    cfg = tpl
    cfg["llm"]["default_model"] = mname
    if int(ngl) > 0: cfg["llm"]["ngl_override"] = int(ngl)
    if int(ctx) > 0: cfg["llm"]["ctx"] = int(ctx)
    cfg["voice"]["piper_model"] = f"models/tts/{piper}.onnx"
    cfg["voice"]["cpu"] = False
    cfg["voice"]["engine"] = "auto"
    print("      config.json dibuat.")
else:
    cfg = rd(out_p)
    if mname: cfg.setdefault("llm", {})["default_model"] = mname
    for sec in ("llm", "voice"):
        if sec not in cfg:
            cfg[sec] = tpl[sec]; continue
        for k, v in tpl[sec].items():
            if k not in cfg[sec]:
                cfg[sec][k] = v
                print(f"      config.json: kunci baru {sec}.{k} = {json.dumps(v)}")
    print("      config.json sudah ada: hanya llm.default_model yang disinkronkan (pakai --force untuk reset penuh).")
with open(out_p, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
PYEOF

# ---------- 7) uji impor ----------
say "[7/8] Uji impor di Python runtime..."
"$PY" -W ignore -c "import onnxruntime, soxr, numpy, piper; print('      onnxruntime', onnxruntime.__version__, onnxruntime.get_available_providers())" \
    || warn "PERINGATAN: uji impor gagal. Kirim output di atas ke Claude."
"$PY" -m py_compile "$APP_OUT"/*.py || warn "PERINGATAN: ada berkas app/*.py yang tidak bisa dikompilasi."
find "$APP_OUT" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
if [ -x "$LLAMA_OUT/llama-server" ]; then
    LD_LIBRARY_PATH="$LLAMA_OUT${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$LLAMA_OUT/llama-server" --version >/dev/null 2>&1 \
        && say "      llama-server bisa dijalankan." \
        || warn "PERINGATAN: llama-server gagal dijalankan (pustaka sistem/driver kurang?). Coba: LD_LIBRARY_PATH=$LLAMA_OUT $LLAMA_OUT/llama-server --version"
fi

# ---------- uji RVC asli ----------
if [ "$SKIP_TEST" = 0 ] && [ -n "$(find "$MODELS/voices" -name voice.onnx -print -quit 2>/dev/null)" ]; then
    say "Uji RVC (build/test_rvc_real.py, lewati dengan --skip-test)..."
    "$PY" "$PKG/build/test_rvc_real.py" --models "$MODELS" --app "$APP_OUT" || warn "PERINGATAN: uji RVC gagal. Kirim output di atas ke Claude."
fi

# ---------- alat impor suara ----------
say "[8/8] Alat impor suara..."
if [ "$NO_TOOLS" = 0 ]; then
    say "      (tools/; lewati dengan --no-tools)"
    mt=(--llm "$LLM" --out "$OUT" --python-version "$PYVER"); [ "$FORCE" = 1 ] && mt+=(--force)
    if ! bash "$PKG/build/make_tools.sh" "${mt[@]}"; then
        warn ""
        warn "!!! PERINGATAN: ALAT IMPOR SUARA GAGAL DIRAKIT. Aplikasi utama tetap jalan."
        warn "      Ulangi sendiri: ./build/make_tools.sh --llm $LLM"
    fi
else
    say "      dilewati (--no-tools)"
fi

say ""
say "SELESAI: $OUT"
say "  runtime/python : $(size_of "$PYDIR")"
say "  runtime/llama  : $(size_of "$LLAMA_OUT")"
say "  app            : $(size_of "$APP_OUT")"
say "  models         : $(size_of "$MODELS")"
say "    models/rvc    : $(size_of "$MODELS/rvc")"
say "    models/voices : $(size_of "$MODELS/voices")"
say "  tools          : $(size_of "$OUT/tools")"
say "  TOTAL          : $(size_of "$OUT")"
if [ "$NO_TOOLS" = 0 ] && [ ! -f "$(py_site "$OUT/tools/python")/.tools_ok_v3" ]; then
    warn "!!! ALAT IMPOR SUARA TIDAK LENGKAP: tombol 'Tambah suara' belum bisa dipakai. Lihat pesan PERINGATAN di atas."
fi
say ""
if [ -z "$(find "$MODELS/voices" \( -name voice.onnx -o -name '*.pth' \) -print -quit 2>/dev/null)" ]; then
    say "Belum ada suara. Jalankan build lagi dengan --voices <folder .pth>, atau pakai tombol 'Tambah suara' di aplikasi."
fi
say "Jalankan: $OUT/start.sh"
