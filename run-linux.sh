#!/usr/bin/env bash
# Starts the Linux desktop build of Lumen TV. The first run also adds a menu
# entry with the TV logo, so the taskbar shows the right icon on Wayland.
here="$(cd "$(dirname "$0")" && pwd)"
bin="$here/lumen_tv/build/linux/x64/release/bundle/lumen_tv"
icon="$here/lumen_tv/build/linux/x64/release/bundle/data/flutter_assets/assets/images/logo.png"
apps="$HOME/.local/share/applications"
icons="$HOME/.local/share/icons/hicolor/256x256/apps"
if ! grep -qF "Icon=$icons/com.lumentv.lumen_tv.png" "$apps/com.lumentv.lumen_tv.desktop" 2>/dev/null; then
  mkdir -p "$apps" "$icons"
  cp "$icon" "$icons/com.lumentv.lumen_tv.png"
  cat > "$apps/com.lumentv.lumen_tv.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=Lumen TV
Comment=Live TV guide and player
Exec="$bin"
Icon=$icons/com.lumentv.lumen_tv.png
StartupWMClass=com.lumentv.lumen_tv
Categories=AudioVideo;Video;TV;
DESKTOP
fi
exec "$bin" "$@"
