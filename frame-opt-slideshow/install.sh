#!/bin/bash
# Adds the Friday flip to a frame that runs /opt/slideshow/display.sh
# (slideshow-display.service). Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install.sh | bash
#
# Backs up the current display.sh, installs the new one, restarts the display.
# Undo: cp /opt/slideshow/display.sh.bak-<time> /opt/slideshow/display.sh
#       systemctl restart slideshow-display.service
set -euo pipefail

URL="https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/display.sh"
DST="/opt/slideshow/display.sh"
SERVICE="slideshow-display.service"

[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }
[[ -f "$DST" ]] || { echo "$DST not found; this installer is for the /opt/slideshow frame."; exit 1; }

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
curl -fsSL "$URL" -o "$tmp"
bash -n "$tmp" || { echo "Downloaded display.sh has a syntax error; nothing changed."; exit 1; }

# xwininfo keeps the Friday crossfade in sync. Without it Fridays still flip,
# just without the fade.
if ! command -v xwininfo >/dev/null; then
    echo "Installing xwininfo (for the Friday crossfade)..."
    if command -v apt-get >/dev/null; then apt-get install -y x11-utils >/dev/null
    elif command -v pacman >/dev/null; then pacman -S --noconfirm xorg-xwininfo >/dev/null
    elif command -v dnf >/dev/null; then dnf install -y xwininfo >/dev/null
    elif command -v apk >/dev/null; then apk add xwininfo >/dev/null
    fi || true
    command -v xwininfo >/dev/null || echo "NOTE: couldn't install xwininfo; Fridays will flip without the fade."
fi

backup="$DST.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$DST" "$backup"
echo "Backed up old display.sh to $backup"

owner="$(stat -c %U:%G "$DST")"
install -m 755 -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$DST"

systemctl restart "$SERVICE"
sleep 3
systemctl is-active --quiet "$SERVICE" && echo "Installed. $SERVICE restarted and running." \
    || { echo "WARNING: $SERVICE is not running. Restore with: cp $backup $DST && systemctl restart $SERVICE"; exit 1; }
echo "Fridays now flip Fri/Sat/Sun every 3 seconds with a fade; a day label shows at the top."
