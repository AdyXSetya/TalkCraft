#!/usr/bin/env bash
# start.sh - menjalankan TalkCraft (Linux / WSL2). Padanan start.bat. Jalankan dari dist/TalkCraft (hasil build), bukan dari root proyek.
#   ./start.sh                 # normal
#   ./start.sh --no-browser    # tanpa membuka browser (WSL: buka sendiri http://127.0.0.1:8081 dari Edge/Chrome Windows)
#   ./start.sh --no-voice      # tanpa suara
cd "$(dirname "${BASH_SOURCE[0]}")" || exit 1
HERE="$(pwd)"
mkdir -p data/logs
LOG="$HERE/data/logs/start.log"
PY=""
for c in runtime/python/bin/python3.[0-9]* runtime/python/bin/python3; do
    case "$c" in *-config) continue ;; esac
    [ -x "$c" ] && { PY="$HERE/$c"; break; }
done
LN="$HERE/app/launcher.py"
{ echo "start.sh dijalankan dari: $HERE"; echo "python : ${PY:-<tidak ada>}"; echo "launcher: $LN"; } > "$LOG"

if [ -z "$PY" ]; then
    echo "[GAGAL] runtime/python tidak ada. Folder ini bukan hasil build lengkap." >&2
    echo "        Jalankan start.sh dari dist/TalkCraft (hasil ./setup.sh atau ./build/build.sh)." >&2
    echo "GAGAL: python tidak ada" >> "$LOG"; exit 1
fi
[ -f "$LN" ] || { echo "[GAGAL] Tidak ada: $LN" >&2; echo "GAGAL: launcher.py tidak ada" >> "$LOG"; exit 1; }

echo "TalkCraft versi: $(cat "$HERE/VERSION" 2>/dev/null || echo tidak-diketahui)"
"$PY" "$LN" "$@" &
CP=$!
trap 'kill -TERM "$CP" 2>/dev/null' TERM HUP INT
wait "$CP"; RC=$?
trap - TERM HUP INT
wait "$CP" 2>/dev/null; RC=$?
echo "kode keluar: $RC" >> "$LOG"
if [ "$RC" != 0 ]; then
    echo >&2
    echo "Aplikasi berhenti dengan error (kode $RC)." >&2
    echo "Log: $HERE/data/logs  (start.log, server.log, llama.log)" >&2
fi
exit "$RC"
