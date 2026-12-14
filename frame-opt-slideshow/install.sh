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

backup="$DST.bak-$(date +%Y%m%d-%H%M%S)"
cp -p "$DST" "$backup"
echo "Backed up old display.sh to $backup"

owner="$(stat -c %U:%G "$DST")"
install -m 755 -o "${owner%%:*}" -g "${owner##*:}" "$tmp" "$DST"

systemctl restart "$SERVICE"
sleep 3
systemctl is-active --quiet "$SERVICE" && echo "Installed. $SERVICE restarted and running." \
    || { echo "WARNING: $SERVICE is not running. Restore with: cp $backup $DST && systemctl restart $SERVICE"; exit 1; }
echo "Fridays now flip Fri/Sat/Sun photos every 10 seconds; other days unchanged."
