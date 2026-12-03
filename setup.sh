#!/usr/bin/env bash
# setup.sh - menyiapkan bahan build (deps/) lalu build. Padanan setup.bat. Contoh: ./setup.sh --llama cpu | ./setup.sh --setup-only
exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/build/setup.sh" "$@"
