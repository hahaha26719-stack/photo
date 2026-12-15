#!/bin/bash
# Video days. Videos are kept in a library (/opt/slideshow/videos/library,
# each downloaded and converted once, under a name you choose). Each date
# points at one library video; dates can share a video or use different ones.
# On a scheduled date the frame plays that date's video, then shows the
# day's picture for as long as the video lasted, repeating all day, and the
# background music is off.
#
# Run as root (S = the script URL below):
#   S=https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/add-video.sh
#   curl -fsSL $S | bash -s 2026-12-20 'https://...link...' nigun   # new video, saved as "nigun"
#   curl -fsSL $S | bash -s 2026-12-27 nigun                        # reuse a saved video
#   curl -fsSL $S | bash -s list                                    # library + schedule
#   curl -fsSL $S | bash -s remove 2026-12-20                       # unschedule a date (video stays saved)
#   curl -fsSL $S | bash -s delete nigun                            # delete a saved video + its dates
#
# Safe to lose SSH while it converts; progress: tail -f /var/log/slideshow/convert.log
set -euo pipefail
trap '' HUP                      # keep going if the SSH connection drops
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

VID_DIR="/opt/slideshow/videos"
LIB="$VID_DIR/library"
LOG="/var/log/slideshow/convert.log"
mkdir -p "$LIB" "$(dirname "$LOG")"
owner="$(stat -c %U:%G /opt/slideshow/display.sh)"
chown "$owner" "$VID_DIR" "$LIB"

# Older setup kept real files as videos/DATE.mp4: move them into the library.
for f in "$VID_DIR"/????-??-??.*; do
    [[ -f "$f" && ! -L "$f" ]] || continue
    name="$(basename "${f%.*}")"
    mv "$f" "$LIB/$name.mp4"
    ln -s "library/$name.mp4" "$VID_DIR/$name.mp4"
done

schedule() {   # schedule DATE NAME
    rm -f "$VID_DIR/$1".*
    ln -s "library/$2.mp4" "$VID_DIR/$1.mp4"
    chown -h "$owner" "$VID_DIR/$1.mp4"
    echo "Scheduled: $1 ($(date -d "$1" '+%A, %B %-d')) -> $2"
}

case "${1:-}" in
    list)
        echo "Saved videos:"
        for f in "$LIB"/*.mp4; do [[ -f "$f" ]] && echo "  $(basename "${f%.mp4}")  ($(du -h "$f" | cut -f1))"; done
        echo "Schedule:"
        for f in "$VID_DIR"/????-??-??.*; do
            [[ -L "$f" ]] && echo "  $(basename "${f%.*}") -> $(basename "$(readlink "$f")" .mp4)"
        done
        exit 0 ;;
    remove)
        [[ -n "${2:-}" ]] || { echo "Usage: ... remove YYYY-MM-DD"; exit 1; }
        rm -fv "$VID_DIR/$2".*
        exit 0 ;;
    delete)
        [[ -n "${2:-}" && -f "$LIB/$2.mp4" ]] || { echo "No saved video named '${2:-}'."; exit 1; }
        for f in "$VID_DIR"/????-??-??.*; do
            [[ -L "$f" && "$(basename "$(readlink "$f")")" == "$2.mp4" ]] && rm -v "$f"
        done
        rm -v "$LIB/$2.mp4"
        exit 0 ;;
esac

day="${1:-}"; src="${2:-}"; name="${3:-}"
[[ "$day" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && date -d "$day" >/dev/null 2>&1 \
    || { echo "First argument must be a date like 2026-12-20 (or list / remove / delete)."; exit 1; }
[[ -n "$src" ]] || { echo "Second argument: a video link, a file, or the name of a saved video."; exit 1; }

# Reuse a saved video
if [[ "$src" != http* && ! -f "$src" ]]; then
    [[ -f "$LIB/$src.mp4" ]] || { echo "No saved video named '$src'. Saved: $(ls "$LIB" | sed 's/\.mp4$//' | tr '\n' ' ')"; exit 1; }
    schedule "$day" "$src"
    exit 0
fi

# New video: needs a name
name="${name:-$day}"
[[ "$name" =~ ^[A-Za-z0-9_-]+$ ]] || { echo "Name may only use letters, numbers, - and _."; exit 1; }
[[ -f "$LIB/$name.mp4" ]] && { echo "A saved video is already called '$name'. Pick another name, or reuse it with: ... $day $name"; exit 1; }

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

# The board can't draw more than ~540p smoothly, so convert anything taller
# once, with settings that are cheap to decode (-tune fastdecode).
MAX_H=540
height="$(ffprobe -v error -select_streams v:0 -show_entries stream=height -of csv=p=0 "$tmp/in" 2>/dev/null | head -n1)"
if [[ "${height:-0}" -gt $MAX_H ]]; then
    echo "Converting ${height}p -> ${MAX_H}p (about 10-20 minutes on this board)."
    echo "Safe to close SSH. Progress: tail -f $LOG"
    nice -n 10 ffmpeg -nostdin -hide_banner -loglevel error -stats -i "$tmp/in" \
        -vf scale=-2:$MAX_H -c:v libx264 -preset veryfast -tune fastdecode -crf 23 \
        -c:a aac -b:a 128k -movflags +faststart "$tmp/out.mp4" 2>>"$LOG"
    mv "$tmp/out.mp4" "$LIB/$name.mp4"
else
    mv "$tmp/in" "$LIB/$name.mp4"
fi
chown "$owner" "$LIB/$name.mp4"
echo "Saved video '$name' ($(du -h "$LIB/$name.mp4" | cut -f1))."
schedule "$day" "$name"
