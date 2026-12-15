#!/bin/bash
# doctor.sh — keeps the frame running with nobody around. Runs every 5 minutes
# (slideshow-doctor.timer) as root and logs to /var/log/slideshow/doctor.log.
#   - updates display.sh / the music service if they're out of date (max once a day)
#   - starts the slideshow if it's down; restarts it if nothing is on screen
#   - keeps the background music service running (it turns itself off on video days)
#   - converts today's and upcoming scheduled videos to 540p in the background,
#     one at a time (the board can't play bigger videos smoothly)
#   - cleans up leftover temp files and an expired test date
#
# Install (as root):
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/doctor.sh -o /opt/slideshow/doctor.sh && bash /opt/slideshow/doctor.sh install
# Remove:  systemctl disable --now slideshow-doctor.timer
set -uo pipefail

DIR=/opt/slideshow
VID=$DIR/videos
LOG=/var/log/slideshow/doctor.log
REPO=https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow
MAX_H=540
mkdir -p "$(dirname "$LOG")"
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }

if [[ "${1:-}" == "install" ]]; then
    [[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }
    [[ "$(readlink -f "$0")" == "$DIR/doctor.sh" ]] || cp "$0" "$DIR/doctor.sh"
    chmod 755 "$DIR/doctor.sh"
    cat > /etc/systemd/system/slideshow-doctor.service <<EOF
[Unit]
Description=Slideshow doctor (keeps the frame running)

[Service]
Type=oneshot
ExecStart=/bin/bash $DIR/doctor.sh
EOF
    cat > /etc/systemd/system/slideshow-doctor.timer <<EOF
[Unit]
Description=Run the slideshow doctor every 5 minutes

[Timer]
OnBootSec=3min
OnUnitActiveSec=5min

[Install]
WantedBy=timers.target
EOF
    systemctl daemon-reload
    systemctl enable --now slideshow-doctor.timer
    log "doctor installed"
    echo "Doctor installed: checks the frame every 5 minutes. Log: $LOG"
    exit 0
fi

exec 8>/run/slideshow-doctor.lock
flock -n 8 || exit 0

owner="$(stat -c %U "$DIR/display.sh")"
group="$(stat -c %G "$DIR/display.sh")"
MUSIC_SVC=/etc/systemd/system/slideshow-music.service

# 1. Out of date? Run the installer (at most once a day per version, so a
#    failure can't loop). MARK = a string only the newest display.sh contains.
MARK="framedrop=decoder+vo"
stamp=$DIR/.doctor-updated-${MARK//[^a-z]/}
outdated=no
grep -q "$MARK" "$DIR/display.sh" || outdated=yes
[[ -f "$MUSIC_SVC" ]] && ! grep -q music.sh "$MUSIC_SVC" && outdated=yes
if [[ "$outdated" == yes && -z "$(find "$stamp" -mmin -1440 2>/dev/null)" ]]; then
    touch "$stamp"
    log "out of date -> running install.sh"
    if curl -fsSL "$REPO/install.sh" | bash >> "$LOG" 2>&1; then log "update OK"; else log "update FAILED"; fi
fi

# 2. Expired test date (display.sh ignores it after 60 min anyway).
[[ -n "$(find "$DIR/test_date" -mmin +60 2>/dev/null)" ]] && { rm -f "$DIR/test_date"; log "removed expired test_date"; }

# 3. Slideshow running and showing something?
if ! systemctl is-active --quiet slideshow-display.service && ! pgrep -f "$DIR/display.sh" >/dev/null; then
    log "slideshow not running -> start"
    systemctl start slideshow-display.service
else
    if ! pgrep -u "$owner" -x feh >/dev/null && ! pgrep -u "$owner" -f "$DIR/fader.py" >/dev/null \
       && ! pgrep -u "$owner" -f "mpv --vo" >/dev/null; then
        started="$(systemctl show -p ActiveEnterTimestamp --value slideshow-display.service)"
        up=$(( $(date +%s) - $(date -d "${started:-now}" +%s 2>/dev/null || date +%s) ))
        if (( up > 180 )); then
            log "nothing on screen -> restart slideshow"
            pkill -f "$DIR/display.sh"
            systemctl restart slideshow-display.service
        fi
    fi
fi

# 4. Background music service running (music.sh keeps it silent on video days).
if [[ -f "$MUSIC_SVC" ]]; then
    systemctl is-enabled --quiet slideshow-music.service || systemctl enable slideshow-music.service >/dev/null 2>&1
    systemctl is-active --quiet slideshow-music.service || { log "music not running -> start"; systemctl start slideshow-music.service; }
fi

# 5. Video conversions, one at a time.
if ! pgrep -x ffmpeg >/dev/null; then
    rm -f "$DIR"/.540.mp4 "$DIR"/.convert-*.mp4 2>/dev/null
    find "$DIR" -maxdepth 1 -name '.video-*' -mmin +180 -exec rm -rf {} + 2>/dev/null
    if command -v ffmpeg >/dev/null && command -v ffprobe >/dev/null; then
        today=$(date +%F)
        for f in $(ls "$VID"/????-??-??.* 2>/dev/null | sort); do
            d="$(basename "${f%.*}")"
            [[ "$d" < "$today" ]] && continue
            real="$(readlink -f "$f")"
            [[ -f "$real" ]] || continue
            h="$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$real" 2>/dev/null | head -n1)"
            if [[ "${h:-0}" -gt $MAX_H ]]; then
                tmp="$DIR/.convert-$(basename "$real")"
                log "converting $(basename "$real") (${h}p) -> ${MAX_H}p for $d"
                systemd-run --quiet --collect --unit="slideshow-convert-$(date +%s)" --nice=10 /bin/bash -c \
                    "ffmpeg -nostdin -y -loglevel error -i '$real' -vf scale=-2:$MAX_H -c:v libx264 -preset veryfast -tune fastdecode -crf 23 -c:a aac -b:a 128k -movflags +faststart '$tmp' >> '$LOG' 2>&1 && mv '$tmp' '$real' && chown $owner:$group '$real' && echo \"\$(date '+%F %T') converted $(basename "$real")\" >> '$LOG'"
                break
            fi
        done
    fi
fi

# 6. Heat note (the board slows itself down above ~80°C).
t=$(( $(cat /sys/class/thermal/thermal_zone0/temp 2>/dev/null || echo 0) / 1000 ))
(( t >= 82 )) && log "warning: CPU at ${t}°C"
exit 0
