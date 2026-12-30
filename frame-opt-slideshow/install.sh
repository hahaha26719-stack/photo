#!/bin/bash
# Friday flip + smooth crossfade + day label, for a frame that runs
# /opt/slideshow/display.sh (slideshow-display.service). Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install.sh | bash
#
# Backs up the current display.sh, installs display.sh + fader.py, restarts the display.
# Undo: cp /opt/slideshow/display.sh.bak-<time> /opt/slideshow/display.sh
#       systemctl restart slideshow-display.service
set -euo pipefail

REPO="hahaha26719-stack/photo"
DIR="/opt/slideshow"
DST="$DIR/display.sh"
SERVICE="slideshow-display.service"

[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }
[[ -f "$DST" ]] || { echo "$DST not found; this installer is for the /opt/slideshow frame."; exit 1; }

# Download from the newest commit (the plain 'main' link can be minutes stale).
ref="$(curl -fsSL "https://api.github.com/repos/$REPO/commits/main" 2>/dev/null \
        | sed -n 's/^  "sha": "\([0-9a-f]\{40\}\)".*/\1/p' | head -n1)"
ref="${ref:-main}"
BASE="https://raw.githubusercontent.com/$REPO/$ref/frame-opt-slideshow"
echo "Downloading version ${ref:0:7}"

tmpd="$(mktemp -d)"
trap 'rm -rf "$tmpd"' EXIT
curl -fsSL "$BASE/display.sh" -o "$tmpd/display.sh"
curl -fsSL "$BASE/fader.py"   -o "$tmpd/fader.py"
bash -n "$tmpd/display.sh" || { echo "Downloaded display.sh has a syntax error; nothing changed."; exit 1; }

# pygame (Friday transition) and Pillow (day labels) were installed once
# already; just warn if they're missing instead of reinstalling every time.
/usr/bin/python3 -c "import pygame" >/dev/null 2>&1 \
    || echo "NOTE: python3-pygame missing (apt-get install python3-pygame); Fridays will flip without the transition."

backup="$DST.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$DST" "$backup"
echo "Backed up old display.sh to $backup"

owner="$(stat -c %U "$DST")"; group="$(stat -c %G "$DST")"
install -m 755 -o "$owner" -g "$group" "$tmpd/display.sh" "$DST"
install -m 644 -o "$owner" -g "$group" "$tmpd/fader.py"   "$DIR/fader.py"

# Music: music.sh turns the music fully off on video days.
curl -fsSL "$BASE/music.sh" -o "$tmpd/music.sh"
bash -n "$tmpd/music.sh" && install -m 755 -o "$owner" -g "$group" "$tmpd/music.sh" "$DIR/music.sh"
MUSIC_SVC=/etc/systemd/system/slideshow-music.service
if [[ -f "$MUSIC_SVC" ]] && ! grep -q "music.sh" "$MUSIC_SVC"; then
    vol="$(sed -n 's/.*--volume=\([0-9]*\).*/\1/p' "$MUSIC_SVC" | head -n1)"
    cat > "$MUSIC_SVC" <<UNIT
[Unit]
Description=Slideshow background music (off on video days)
After=sound.target

[Service]
Type=simple
User=$owner
SupplementaryGroups=audio
Environment=VOLUME=${vol:-100}
ExecStart=$DIR/music.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
    systemctl daemon-reload
    echo "Music service updated: music is off on video days."
fi
[[ -f "$MUSIC_SVC" ]] && systemctl restart slideshow-music.service || true

mkdir -p "$DIR/videos" && chown "$owner:$group" "$DIR/videos"

systemctl restart "$SERVICE"
sleep 3
systemctl is-active --quiet "$SERVICE" && echo "Installed. $SERVICE restarted and running." \
    || { echo "WARNING: $SERVICE is not running. Restore with: cp $backup $DST && systemctl restart $SERVICE"; exit 1; }
echo "Fridays: Fri/Sat/Sun take turns every 3 seconds. Slides are built from /opt/slideshow/slides/sponsors.json when it is installed."
