#!/usr/bin/env bash
# lib.sh - fungsi bersama untuk skrip Linux (setup.sh, build.sh, make_tools.sh, pack.sh). Di-source, bukan dijalankan.
# Padanan Windows: bagian atas setup.ps1 / build.ps1 (Say, Run-Native, Size-Of, Get-File).

PKG="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

say()  { printf '%s\n' "$*"; }
warn() { printf '\033[33m%s\033[0m\n' "$*" >&2; }
die()  { printf '\033[31mGAGAL: %s\033[0m\n' "$*" >&2; exit 1; }

need() {   # need <perintah> <petunjuk>
    command -v "$1" >/dev/null 2>&1 || die "perintah '$1' tidak ada. $2"
}

# ---------- platform ----------
[ "$(uname -s)" = "Linux" ] || die "skrip ini untuk Linux (termasuk WSL2). Di Windows pakai setup.bat / build.ps1."
ARCH="$(uname -m)"
case "$ARCH" in
    x86_64|amd64)  ARCH=x86_64;  UV_TRIPLE="x86_64-unknown-linux-gnu";  LLAMA_ARCH="x64" ;;
    aarch64|arm64) ARCH=aarch64; UV_TRIPLE="aarch64-unknown-linux-gnu"; LLAMA_ARCH="arm64" ;;
    *) die "arsitektur '$ARCH' tidak didukung (x86_64 dan aarch64 saja)." ;;
esac
is_wsl() { grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null; }

# ---------- unduh ----------
fetch() {   # fetch <url> <tujuan>   (curl, 3x coba; bilah progres hanya bila terminal)
    local url="$1" dest="$2" i prog="-sS"
    [ -t 2 ] && prog="--progress-bar"
    for i in 1 2 3; do
        if curl -fL $prog --retry 2 --connect-timeout 20 -o "$dest" "$url"; then return 0; fi
        [ "$i" -lt 3 ] && sleep 3
    done
    die "gagal mengunduh $url"
}
fetch_text() { curl -fsSL --retry 2 --connect-timeout 20 "$1"; }

# ---------- ukuran ----------
size_of() {   # size_of <path> -> "1.23 GB" / "456 MB" / "-"
    [ -e "$1" ] || { printf '%s' "-"; return; }
    local kb; kb=$(du -sk "$1" 2>/dev/null | cut -f1)
    awk -v k="${kb:-0}" 'BEGIN { if (k >= 1048576) printf "%.2f GB", k/1048576; else printf "%.0f MB", k/1024 }'
}
free_gb() {   # free_gb <folder>
    df -Pk "$1" 2>/dev/null | awk 'NR==2 { printf "%.1f", $4/1048576 }'
}

# ---------- uv + Python standalone ----------
# Python TIDAK diambil dari sistem: uv mengunduh CPython standalone (python-build-standalone) yang bisa dipindah-pindah folder.
uv_bin() {   # cari uv: deps/bin/uv, lalu PATH
    if [ -x "${DEPS:-$PKG/deps}/bin/uv" ]; then printf '%s' "${DEPS:-$PKG/deps}/bin/uv"
    elif command -v uv >/dev/null 2>&1; then command -v uv
    else printf ''; fi
}
UV=""
require_uv() {
    UV="$(uv_bin)"
    [ -n "$UV" ] || die "uv tidak ketemu. Jalankan ./setup.sh dulu (ia mengunduh uv ke deps/bin)."
}

# python standalone milik uv -> tersalin ke folder tujuan (relocatable).  python_standalone <versi 3.12> <tujuan> <cache-dir>
python_standalone() {
    local ver="$1" dest="$2" cache="$3" src
    if [ -x "$dest/bin/python3" ]; then return 0; fi
    mkdir -p "$cache"
    UV_PYTHON_INSTALL_DIR="$cache" "$UV" python install "$ver" >&2 || die "uv gagal memasang Python $ver (periksa internet)."
    # folder bernama lengkap (cpython-3.12.x-linux-...), bukan symlink alias cpython-3.12-linux-...
    src="$(find "$cache" -maxdepth 1 -mindepth 1 -type d -name "cpython-${ver}.*-linux-*" | sort -V | tail -1)"
    [ -n "$src" ] && [ -x "$src/bin/python3" ] || die "Python $ver standalone tidak ditemukan di $cache"
    rm -rf "$dest"; mkdir -p "$(dirname "$dest")"
    cp -a "$src" "$dest"
    prune_python "$dest"
}
prune_python() {   # buang yang tidak diperlukan runtime (tes, header, contoh). tkinter dipertahankan (dialog pilih folder).
    local d="$1" lib
    rm -rf "$d/include" "$d/share" "$d/lib/pkgconfig"
    for lib in "$d"/lib/python3.*; do
        [ -d "$lib" ] || continue
        rm -rf "$lib/test" "$lib/idlelib" "$lib/turtledemo" "$lib/ensurepip" "$lib"/config-3.*
        find "$lib" -name '__pycache__' -type d -prune -exec rm -rf {} + 2>/dev/null || true
    done
    rm -f "$d"/bin/idle* "$d"/bin/2to3* "$d"/bin/pydoc* "$d"/bin/python3*-config "$d"/lib/libpython3*.a
}
py_bin() { # py_bin <folder python> -> path python3
    for c in "$1"/bin/python3.[0-9]* "$1"/bin/python3; do
        case "$c" in *-config) continue ;; esac
        [ -x "$c" ] && { printf '%s' "$c"; return; }
    done
    printf '%s' "$1/bin/python3"
}
py_site() { # py_site <folder python> -> site-packages
    local d; d=$(ls -d "$1"/lib/python3.*/site-packages 2>/dev/null | sort -V | tail -1)
    printf '%s' "${d:-$1/lib/python3/site-packages}"
}
py_has() { # py_has <python> "mod1, mod2"  -> 0 bila semua bisa diimpor
    "$1" -W ignore -c "import $2" >/dev/null 2>&1
}
