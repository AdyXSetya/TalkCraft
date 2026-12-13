#!/usr/bin/env bash
# buat-shortcut.sh - memasang TalkCraft ke menu aplikasi Linux (ikon + .desktop) dan Desktop bila ada.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ICON="$HERE/assets/icon/talkcraft-256.png"
APPS="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
ICONS="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor"
mkdir -p "$APPS"
for s in 48 64 128 256 512; do
  [ -f "$HERE/assets/icon/talkcraft-$s.png" ] || continue
  mkdir -p "$ICONS/${s}x${s}/apps"; cp "$HERE/assets/icon/talkcraft-$s.png" "$ICONS/${s}x${s}/apps/talkcraft.png"
done
F="$APPS/talkcraft.desktop"
cat > "$F" <<EOT
[Desktop Entry]
Type=Application
Name=TalkCraft
Comment=Asisten suara lokal
Exec="$HERE/start.sh"
Path=$HERE
Icon=talkcraft
Terminal=false
Categories=AudioVideo;Utility;
StartupWMClass=TalkCraft
EOT
chmod +x "$F"
D="$(xdg-user-dir DESKTOP 2>/dev/null || echo "$HOME/Desktop")"
[ -d "$D" ] && { cp "$F" "$D/TalkCraft.desktop"; chmod +x "$D/TalkCraft.desktop"; gio set "$D/TalkCraft.desktop" metadata::trusted true 2>/dev/null || true; }
command -v update-desktop-database >/dev/null && update-desktop-database "$APPS" 2>/dev/null
echo "Terpasang: $F"
