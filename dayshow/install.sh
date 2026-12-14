#!/bin/bash
# One-command installer for dayshow. Run on the frame:
#   sudo bash install.sh
# Self-contained: embeds dayshow.sh and the systemd unit. Safe to re-run.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root: sudo bash $0"; exit 1; }

# --- detect the frame's user (not hard-coded to "pi") ---
FRAME_USER=""
if [[ -f /etc/systemd/system/slideshow.service ]]; then
    FRAME_USER="$(sed -n 's/^User=//p' /etc/systemd/system/slideshow.service | head -n1)"
fi
[[ -z "$FRAME_USER" && -n "${SUDO_USER:-}" && "$SUDO_USER" != root ]] && FRAME_USER="$SUDO_USER"
[[ -z "$FRAME_USER" ]] && FRAME_USER="$(awk -F: '$3>=1000 && $3<60000 {print $1; exit}' /etc/passwd)"
[[ -n "$FRAME_USER" ]] || { echo "Could not determine the frame's user."; exit 1; }
FRAME_HOME="$(getent passwd "$FRAME_USER" | cut -d: -f6)"
FRAME_GROUP="$(id -gn "$FRAME_USER")"
echo "Using user '$FRAME_USER' (home: $FRAME_HOME)"

[[ -f /etc/systemd/system/slideshow.service ]] || {
    echo "slideshow.service not found. Run the photo-frame setup (1-setup-after-sd-boot.sh) first."; exit 1; }

cat > "$FRAME_HOME/dayshow.sh" <<'DAYSHOW_EOF'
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
sed -i "s#/home/pi#$FRAME_HOME#g" "$FRAME_HOME/dayshow.sh"
chown "$FRAME_USER:$FRAME_GROUP" "$FRAME_HOME/dayshow.sh"
chmod 755 "$FRAME_HOME/dayshow.sh"

cat > /etc/systemd/system/dayshow.service <<'UNIT_EOF'
[Unit]
Description=Photo frame date-based picker (Friday flips Fri/Sat/Sun)
After=slideshow.service
Requires=slideshow.service

[Service]
Type=simple
User=__U__
Group=__G__
ExecStart=__H__/dayshow.sh
Restart=on-failure
RestartSec=5

[Install]
WantedBy=graphical.target
UNIT_EOF
sed -i "s#__U__#$FRAME_USER#; s#__G__#$FRAME_GROUP#; s#__H__#$FRAME_HOME#" /etc/systemd/system/dayshow.service

# remove the old midnight "next" cron job (dayshow replaces it)
crontab -u "$FRAME_USER" -l 2>/dev/null | grep -v '/tmp/frame_ctl' | crontab -u "$FRAME_USER" - || true

systemctl daemon-reload
systemctl enable dayshow.service
systemctl restart dayshow.service
echo "dayshow installed and running. Midnight 'next' cron removed."
