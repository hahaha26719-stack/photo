#!/bin/bash
# Background sound for the frame (run by slideshow-music.service).
# What plays, re-checked every 20 seconds:
#   - video day (a file named for today in /opt/slideshow/videos): nothing,
#     so the video can use the HDMI sound
#   - a sound file for today in /opt/slideshow/audio (YYYY-MM-DD.*): that, on loop
#   - otherwise: the live Niggunei Chabad Radio stream (24/6). If the stream is
#     down or can't be reached (e.g. Shabbos, no internet), mpv moves on to the
#     files in /opt/slideshow/music, and tries the stream again after them.
MUSIC_DIR=/opt/slideshow/music
AUDIO_DIR=/opt/slideshow/audio
VID_DIR=/opt/slideshow/videos
TEST_FILE=/opt/slideshow/test_date      # same test-date mode as display.sh
MODE_FILE=/opt/slideshow/music_mode     # "stream" (default) or "local", set on the web page
VOLUME="${VOLUME:-100}"
STREAM="https://play.radioking.io/niggunei-chabad1"

today() {
    local d t
    d=$(date +%F)
    if [[ -n "$(find "$TEST_FILE" -mmin -60 2>/dev/null)" ]]; then
        t="$(head -c 10 "$TEST_FILE")"
        [[ "$t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && d="$t"
    fi
    echo "$d"
}

# what should be playing right now ("" = nothing)
wanted() {
    local d f
    d="$(today)"
    compgen -G "$VID_DIR/$d.*" >/dev/null && { echo ""; return; }
    for f in "$AUDIO_DIR/$d".*; do
        [[ -f "$f" ]] && { echo "$f"; return; }
    done
    if [[ "$(cat "$MODE_FILE" 2>/dev/null)" == local ]]; then echo "$MUSIC_DIR"; else echo "stream"; fi
}

pid=""; cur="none"
stop() { [[ -n "$pid" ]] && kill "$pid" 2>/dev/null && wait "$pid" 2>/dev/null; pid=""; }
trap 'stop; exit 0' TERM INT

while true; do
    w="$(wanted)"
    if [[ "$w" != "$cur" ]] || { [[ -n "$w" ]] && ! kill -0 "$pid" 2>/dev/null; }; then
        stop
        if [[ -n "$w" ]]; then
            if [[ "$w" == "stream" ]]; then
                mpv --no-video --no-terminal --really-quiet --ao=alsa --loop-playlist=inf \
                    --network-timeout=15 --volume="$VOLUME" --volume-max=150 "$STREAM" "$MUSIC_DIR" &
            elif [[ -d "$w" ]]; then
                mpv --no-video --no-terminal --really-quiet --ao=alsa --loop-playlist=inf \
                    --volume="$VOLUME" --volume-max=150 "$w" &
            else
                mpv --no-video --no-terminal --really-quiet --ao=alsa --loop-file=inf \
                    --volume="$VOLUME" --volume-max=150 "$w" &
            fi
            pid=$!
            echo "[music] playing $w"
        else
            echo "[music] video day: sound off"
        fi
        cur="$w"
    fi
    sleep 20
done
