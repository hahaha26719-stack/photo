#!/bin/bash
# One-command installer for dayshow. Run on the frame:
#   sudo bash install.sh
# Self-contained: embeds dayshow.sh and the systemd unit. Safe to re-run.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root: sudo bash $0"; exit 1; }

cat > /home/pi/dayshow.sh <<'DAYSHOW_EOF'
#!/bin/bash
#
# dayshow.sh — picks the photo by calendar date (photos are named YYYY-MM-DD.jpg).
#
#   Friday          -> flips between Friday's, Saturday's and Sunday's photo
#                      every FLIP_SECONDS (default 10), all day.
#   Any other day   -> shows that day's own photo (Saturday and Sunday
#                      therefore show their own date normally).
#
# Uses the same symlink + feh --control-pipe mechanism as controller.sh,
# so feh is never restarted. Replaces the midnight "next" cron job.
#
# Usage: dayshow.sh            # run forever (systemd service)
#        dayshow.sh --dry-run [YYYY-MM-DD ...]   # print what would be shown

set -euo pipefail

PHOTO_DIR="${PHOTO_DIR:-/home/pi/photos}"
CURRENT_LINK="${CURRENT_LINK:-/home/pi/slideshow_link/current.jpg}"
STATE_FILE="${STATE_FILE:-/home/pi/.slideshow_current}"
FEH_PIPE="${FEH_PIPE:-/tmp/feh_pipe}"
LOGFILE="${LOGFILE:-/var/log/slideshow.log}"
FLIP_SECONDS="${FLIP_SECONDS:-10}"

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') [dayshow] $*" >> "$LOGFILE" 2>/dev/null || true; }

# find_photo YYYY-MM-DD -> prints path of the photo for that date, if any
find_photo() {
    local ext
    for ext in jpg jpeg png JPG JPEG PNG; do
        [[ -f "$PHOTO_DIR/$1.$ext" ]] && { echo "$PHOTO_DIR/$1.$ext"; return 0; }
    done
    return 1
}

# plan YYYY-MM-DD -> prints the dates to show, one per line.
# Friday (%u == 5): Friday, Saturday, then Sunday. Otherwise: the day itself.
plan() {
    if [[ "$(date -d "$1" +%u)" == 5 ]]; then
        echo "$1"
        date -d "$1 +1 day" +%F
        date -d "$1 +2 day" +%F
    else
        echo "$1"
    fi
}

if [[ "${1:-}" == "--dry-run" ]]; then
    shift
    for d in "$@"; do
        echo "$d ($(date -d "$d" +%a)): $(plan "$d" | tr '\n' ' ')"
    done
    exit 0
fi

show() {
    local target="$1"
    [[ "$(readlink "$CURRENT_LINK" 2>/dev/null || true)" == "$target" ]] && return 0
    ln -sfn "$target" "$CURRENT_LINK"
    basename "$target" > "$STATE_FILE"
    [[ -p "$FEH_PIPE" ]] && echo "reload" > "$FEH_PIPE"
    log "showing $(basename "$target")"
}

mkdir -p "$(dirname "$CURRENT_LINK")"
log "started (flip every ${FLIP_SECONDS}s on Fridays)"

n=0
while true; do
    mapfile -t dates < <(plan "$(date +%F)")
    # keep only dates that have a photo
    photos=()
    for d in "${dates[@]}"; do
        if p="$(find_photo "$d")"; then photos+=("$p"); else log "no photo for $d"; fi
    done
    if (( ${#photos[@]} > 0 )); then
        show "${photos[$(( n % ${#photos[@]} ))]}"
    fi
    n=$(( n + 1 ))
    sleep "$FLIP_SECONDS"
done
DAYSHOW_EOF
chown pi:pi /home/pi/dayshow.sh
chmod 755 /home/pi/dayshow.sh

cat > /etc/systemd/system/dayshow.service <<'UNIT_EOF'
[Unit]
Description=Photo frame date-based picker (Friday flips Fri/Sat/Sun)
After=slideshow.service
Requires=slideshow.service

[Service]
Type=simple
User=pi
Group=pi
ExecStart=/home/pi/dayshow.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical.target
UNIT_EOF

# remove the old midnight "next" cron job (dayshow replaces it)
crontab -u pi -l 2>/dev/null | grep -v '/tmp/frame_ctl' | crontab -u pi - || true

systemctl daemon-reload
systemctl enable dayshow.service
systemctl restart dayshow.service
echo "dayshow installed and running. Midnight 'next' cron removed."
