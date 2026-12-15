#!/bin/bash
# Background music for the frame (run by slideshow-music.service).
# Loops everything in /opt/slideshow/music, except on video days (a file
# named for today in /opt/slideshow/videos): then the music is fully off,
# so the video can use the HDMI sound. Re-checks every 20 seconds.
MUSIC_DIR=/opt/slideshow/music
VID_DIR=/opt/slideshow/videos
TEST_FILE=/opt/slideshow/test_date      # same test-date mode as display.sh
VOLUME="${VOLUME:-100}"

today() {
    local d t
    d=$(date +%F)
    if [[ -n "$(find "$TEST_FILE" -mmin -60 2>/dev/null)" ]]; then
        t="$(head -c 10 "$TEST_FILE")"
        [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && d="$t"
    fi
    echo "$d"
}

pid=""
trap '[[ -n "$pid" ]] && kill "$pid" 2>/dev/null; exit 0' TERM INT

while true; do
    if compgen -G "$VID_DIR/$(today).*" >/dev/null; then
        if [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; then
            kill "$pid"; wait "$pid" 2>/dev/null
            echo "[music] video day: music off"
        fi
        pid=""
    elif [[ -z "$pid" ]] || ! kill -0 "$pid" 2>/dev/null; then
        mpv --no-video --no-terminal --really-quiet --ao=alsa --loop-playlist=inf \
            --volume="$VOLUME" --volume-max=150 "$MUSIC_DIR" &
        pid=$!
        echo "[music] music on"
    fi
    sleep 20
done
