#!/bin/bash
# whatmusic: shows what the frame's background music is playing right now.
# Install (as root):
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/whatmusic.sh -o /usr/local/bin/whatmusic && chmod 755 /usr/local/bin/whatmusic
# Then just type:  whatmusic
API="https://api.radioking.io/widget/radio/niggunei-chabad1/track/current"

# the music player = the process named mpv that runs with --no-video
pid=""
for p in $(pgrep -x mpv); do
    if tr '\0' ' ' < "/proc/$p/cmdline" | grep -q -- "--no-video"; then pid="$p"; break; fi
done
if [[ -z "$pid" ]]; then
    state="$(systemctl is-active slideshow-music 2>/dev/null)"
    if [[ "$state" == active ]]; then
        echo "Nothing is playing: today is a video day, so the music is off."
    else
        echo "Nothing is playing: the music service is $state. Start it with: systemctl start slideshow-music"
    fi
    exit 0
fi

args="$(tr '\0' ' ' < "/proc/$pid/cmdline")"

# A sound file made for today (loops all day)
if [[ "$args" == */audio/* ]]; then
    f="$(grep -o '/opt/slideshow/audio/[^ ]*' <<< "$args" | head -n1)"
    echo "Today's own sound, on a loop: $(basename "$f")"
    exit 0
fi

# Everyday music: the live stream, with local files as backup.
# Connected to the stream (an open connection from mpv) = the stream is playing.
live=yes
if command -v ss >/dev/null && [[ $EUID -eq 0 ]]; then
    ss -tnp 2>/dev/null | grep -q "pid=$pid," || live=no
fi

if [[ "$live" == yes && "$args" == *radioking* ]]; then
    if song="$(curl -fsS --max-time 8 "$API" 2>/dev/null)" && [[ -n "$song" ]]; then
        python3 - "$song" <<'EOF'
import json, sys
t = json.loads(sys.argv[1])
print("Live: Niggunei Chabad Radio")
print("Now playing: %s" % t.get("title", "?"))
if t.get("artist"): print("Artist:      %s" % t["artist"])
if t.get("album"):  print("Album:       %s" % t["album"])
print("(the name can be a few seconds ahead of the sound)")
EOF
    else
        echo "Live: Niggunei Chabad Radio (couldn't look up the song name right now)"
    fi
else
    f="$(ls -l /proc/$pid/fd 2>/dev/null | grep -o '/opt/slideshow/music/[^ ]*' | head -n1)"
    echo "Backup music (the live stream isn't available): ${f:+$(basename "$f")}"
    echo "It tries the live stream again when this file ends."
fi
