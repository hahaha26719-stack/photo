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

# pygame = smooth fade, Pillow = day labels, DejaVu = label font.
echo "Installing python3-pygame, python3-pil, fonts-dejavu-core (if missing)..."
pkgs="python3-pygame python3-pil fonts-dejavu-core"
if ! DEBIAN_FRONTEND=noninteractive apt-get install -y $pkgs >/dev/null 2>&1; then
    apt-get update -qq >/dev/null 2>&1 || true
    DEBIAN_FRONTEND=noninteractive apt-get install -y $pkgs >/dev/null 2>&1 \
        || echo "NOTE: package install failed; Fridays will flip without the smooth fade."
fi
/usr/bin/python3 -c "import pygame" 2>/dev/null && echo "pygame OK" || echo "NOTE: pygame missing; no smooth fade."

backup="$DST.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$DST" "$backup"
echo "Backed up old display.sh to $backup"

owner="$(stat -c %U "$DST")"; group="$(stat -c %G "$DST")"
install -m 755 -o "$owner" -g "$group" "$tmpd/display.sh" "$DST"
install -m 644 -o "$owner" -g "$group" "$tmpd/fader.py"   "$DIR/fader.py"

systemctl restart "$SERVICE"
sleep 3
systemctl is-active --quiet "$SERVICE" && echo "Installed. $SERVICE restarted and running." \
    || { echo "WARNING: $SERVICE is not running. Restore with: cp $backup $DST && systemctl restart $SERVICE"; exit 1; }
echo "Fridays: Fri/Sat/Sun every 3 seconds with a smooth fade. Day label at the top every day."
