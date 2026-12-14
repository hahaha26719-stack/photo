#!/bin/bash
# Schedule a video for a date. On that date the frame plays the video, then
# shows the day's picture for as long as the video lasted, and repeats all
# day. The background music is off that whole day.
#
# Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/add-video.sh | bash -s 2026-12-15 'https://...video-link...'
#   ... | bash -s 2026-12-15 /path/to/video.mp4     # a file already on the frame
#   ... | bash -s list                              # show scheduled videos
#   ... | bash -s remove 2026-12-15                 # unschedule a date
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

VID_DIR="/opt/slideshow/videos"
mkdir -p "$VID_DIR"
owner="$(stat -c %U:%G /opt/slideshow/display.sh)"
chown "$owner" "$VID_DIR"

case "${1:-}" in
    list)
        ls -lh "$VID_DIR" | tail -n +2 | awk '{print $5, $9}' || true
        exit 0 ;;
    remove)
        [[ -n "${2:-}" ]] || { echo "Usage: ... remove YYYY-MM-DD"; exit 1; }
        rm -fv "$VID_DIR/$2".*
        exit 0 ;;
esac

day="${1:-}"; src="${2:-}"
[[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && date -d "$day" >/dev/null 2>&1 \
    || { echo "First argument must be a date like 2026-12-15."; exit 1; }
[[ -n "$src" ]] || { echo "Second argument must be a video link or file."; exit 1; }

APT="apt-get -o DPkg::Lock::Timeout=900"
need=""
command -v mpv >/dev/null || need="$need mpv"
command -v ffmpeg >/dev/null || need="$need ffmpeg"
if [[ -n "$need" ]]; then
    echo "Installing$need (one time; waits if another install is running)..."
    DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends $need >/dev/null 2>&1 \
        || { $APT update -qq >/dev/null 2>&1 || true
             DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends $need; }
fi

tmp="$(mktemp -d /opt/slideshow/.video-XXXX)"
trap 'rm -rf "$tmp"' EXIT
if [[ -f "$src" ]]; then
    cp "$src" "$tmp/in"
else
    echo "Downloading..."
    curl -fL --retry 3 -o "$tmp/in" "$src"
    size=$(stat -c %s "$tmp/in")
    if (( size < 500000 )); then
        echo "Download is only $size bytes, so it's probably an error page. The link may have expired."
        exit 1
    fi
fi

# The board can't decode full-HD smoothly, so convert anything taller than
# 720p once, with settings that are cheap to decode (-tune fastdecode).
height="$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$tmp/in" 2>/dev/null | head -n1)"
out="$VID_DIR/$day.mp4"
if [[ "${height:-0}" -gt 720 ]]; then
    echo "Converting ${height}p -> 720p so it plays smoothly (takes a few minutes, once)..."
    nice -n 10 ffmpeg -nostdin -hide_banner -loglevel error -stats -i "$tmp/in" \
        -vf scale=-2:720 -c:v libx264 -preset veryfast -tune fastdecode -crf 23 \
        -c:a aac -b:a 128k -movflags +faststart "$tmp/out.mp4"
    rm -f "$VID_DIR/$day".*          # one video per date
    mv "$tmp/out.mp4" "$out"
else
    rm -f "$VID_DIR/$day".*
    mv "$tmp/in" "$out"
fi
chown "$owner" "$out"
echo "Scheduled: $out ($(du -h "$out" | cut -f1)) for $day ($(date -d "$day" +%A))."
echo "To try it now: echo $day > /opt/slideshow/test_date && systemctl restart slideshow-display.service"
