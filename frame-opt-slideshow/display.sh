#!/usr/bin/env bash
# Reads state.json and decides what to show full-screen with feh:
#   - If TODAY is a scheduled skip date  -> show a BLACK screen.
#   - If TODAY is a Friday               -> flip Friday's, Saturday's and
#                                           Sunday's photos every 3 seconds,
#                                           with a smooth crossfade (fader.py).
#   - Otherwise                          -> show the photo named for today's date.
# A small label at the top shows the weekday; on Friday, Saturday's and
# Sunday's photos say "Friday · Picture for Saturday, December 19".
# Runs as the desktop user under X.

STATE="/opt/slideshow/state.json"
IMG_DIR="/opt/slideshow/images"
BLACK_IMG="/opt/slideshow/black.png"
TEST_IMG="/opt/slideshow/test.png"
FLIP_SECONDS=3    # Friday: seconds each photo stays up

export DISPLAY=:0

# Make sure the black + test placeholder images exist (created once).
python3 - <<'PYGEN' 2>/dev/null || true
try:
    from PIL import Image, ImageDraw, ImageFont
    import os

    W, H = 1920, 1080

    # --- solid black screen (used for skipped days / fallbacks) ---
    if not os.path.exists("/opt/slideshow/black.png"):
        Image.new("RGB", (W, H), (0, 0, 0)).save("/opt/slideshow/black.png")

    # --- friendly test/placeholder image (shown until you upload photos) ---
    if not os.path.exists("/opt/slideshow/test.png"):
        img = Image.new("RGB", (W, H), (20, 30, 55))
        d = ImageDraw.Draw(img)

        def load_font(size):
            for p in ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
                      "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
                try:
                    return ImageFont.truetype(p, size)
                except Exception:
                    pass
            return ImageFont.load_default()

        big  = load_font(90)
        small = load_font(48)

        def centered(text, font, y, fill):
            bbox = d.textbbox((0, 0), text, font=font)
            tw = bbox[2] - bbox[0]
            d.text(((W - tw) / 2, y), text, font=font, fill=fill)

        centered("Slideshow Ready", big,  380, (125, 211, 252))
        centered("Upload your photos from the web UI", small, 520, (200, 210, 230))
        centered("This test image goes away once photos are added", small, 600, (120, 130, 150))
        img.save("/opt/slideshow/test.png")
except Exception:
    pass
PYGEN

# Wait until the X server on :0 is actually accepting connections before we
# try to draw. This avoids the "Can't open X display" feh error loop on boot.
# We wait indefinitely (up to ~5 min of logging) rather than giving up and
# spinning feh against a dead display.
_waited=0
until xset q >/dev/null 2>&1; do
    if (( _waited % 10 == 0 )); then
        echo "[display] waiting for X server on :0… (${_waited}s)"
    fi
    sleep 2
    _waited=$((_waited + 2))
done
echo "[display] X server is up after ${_waited}s."

# Never blank / power-save the screen (prevents random "No signal" on HDMI).
xset s off        2>/dev/null || true
xset s noblank    2>/dev/null || true
xset -dpms        2>/dev/null || true

# Track which day / target we last displayed so we can refresh when the day rolls over.
LAST_SHOWN=""

FADE_SECONDS=0.6                        # Friday: crossfade length (0 = instant switch, no fade)
FADER="/opt/slideshow/fader.py"         # smooth fullscreen crossfader (pygame)
FRAMES_ROOT="/dev/shm/slideshow-frames" # labeled copies live in RAM, not on the SD card
VIEWER_PID=""

# Python that has Pillow (system python3, else the web app's venv).
PY_PIL="python3"
for _py in /usr/bin/python3 /opt/slideshow/venv/bin/python; do
    if [[ -x "$_py" ]] && "$_py" -c "import PIL" 2>/dev/null; then PY_PIL="$_py"; break; fi
done

# render TODAY FILE... -> writes a labeled copy of each file into a fresh dir
# and prints the paths in order. Label at the top: the weekday. On Friday,
# Saturday's/Sunday's photo says "Friday · Picture for Saturday, December 19".
render() {
    local out="$FRAMES_ROOT/$(date +%s%N)"
    "$PY_PIL" - "$1" "$out" "${@:2}" <<'PYRENDER'
import sys, os, datetime
from PIL import Image, ImageDraw, ImageFont

today = datetime.date.fromisoformat(sys.argv[1])
out, srcs = sys.argv[2], sys.argv[3:]
os.makedirs(out, exist_ok=True)

def load_font(size):
    for p in ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
              "/usr/share/fonts/truetype/liberation/LiberationSans-Bold.ttf",
              "/usr/share/fonts/TTF/DejaVuSans-Bold.ttf"):
        try:
            return ImageFont.truetype(p, size)
        except Exception:
            pass
    try:
        return ImageFont.load_default(size)
    except TypeError:
        return ImageFont.load_default()

def label_for(src):
    base = os.path.splitext(os.path.basename(src))[0]
    try:
        d = datetime.date.fromisoformat(base)
    except ValueError:
        return None                      # black / test image: no label
    day = today.strftime("%A")
    if today.weekday() == 4 and d != today:   # Friday showing Sat/Sun
        return f"{day}  \u00b7  Picture for {d.strftime('%A, %B')} {d.day}"
    return day

for i, src in enumerate(srcs):
    im = Image.open(src).convert("RGB")
    text = label_for(src)
    if text:
        W, H = im.size
        s = max(20, H // 28)
        f = load_font(s)
        ov = Image.new("RGBA", im.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(ov)
        b = d.textbbox((0, 0), text, font=f)
        tw, th = b[2] - b[0], b[3] - b[1]
        px, py = s, s // 2
        x0 = (W - tw) // 2 - px
        y0 = max(6, s // 3)
        box = (x0, y0, x0 + tw + 2 * px, y0 + th + 2 * py)
        try:
            d.rounded_rectangle(box, radius=(box[3] - box[1]) // 2, fill=(0, 0, 0, 160))
        except AttributeError:
            d.rectangle(box, fill=(0, 0, 0, 160))
        d.text((x0 + px - b[0], y0 + py - b[1]), text, font=f, fill=(255, 255, 255, 255))
        im = Image.alpha_composite(im.convert("RGBA"), ov).convert("RGB")
    p = os.path.join(out, f"{i}.jpg")
    im.save(p, quality=92)
    print(p)
PYRENDER
}

fader_ok() {
    [[ -f "$FADER" ]] && /usr/bin/python3 -c "import pygame" >/dev/null 2>&1
}

# stop every picture viewer this user runs except PID $1
stop_viewers_except() {
    local p
    for p in $(pgrep -u "$(id -u)" -x feh) $(pgrep -u "$(id -u)" -f "$FADER"); do
        [[ "$p" != "$1" ]] && kill "$p" 2>/dev/null
    done
}

# start_viewer CMD... -> start the new viewer first, then remove the old one,
# so the screen never flashes black between pictures. Returns 1 if the new
# viewer died during start-up (the old one is then left on screen).
start_viewer() {
    "$@" &
    local new=$!
    sleep 3
    if ! kill -0 "$new" 2>/dev/null; then
        echo "[display] viewer exited early: $1"
        return 1
    fi
    stop_viewers_except "$new"
    VIEWER_PID=$new
}

feh_cmd() {
    feh --fullscreen --no-menus --hide-pointer --zoom fill --borderless "$@"
}

# show TODAY FILE...  — one file: show it with its label. Several files
# (Friday): hold each FLIP_SECONDS, smooth crossfade between them, loop.
show() {
    local today="$1"; shift
    echo "[display] Showing: $*"

    local pics=()
    mapfile -t pics < <(render "$today" "$@")
    if (( ${#pics[@]} != $# )); then
        echo "[display] label render failed; showing photos without labels"
        pics=("$@")
    fi

    if (( ${#pics[@]} == 1 )); then
        start_viewer feh_cmd "${pics[0]}"
    elif fader_ok && start_viewer /usr/bin/python3 "$FADER" "$FLIP_SECONDS" "$FADE_SECONDS" "${pics[@]}"; then
        :
    else
        echo "[display] smooth fader unavailable; plain flip"
        start_viewer feh_cmd --slideshow-delay "$FLIP_SECONDS" "${pics[@]}"
    fi

    # drop labeled copies from earlier days (the viewer has today's loaded)
    local d keep
    keep="$(dirname "${pics[0]}")"
    for d in "$FRAMES_ROOT"/*; do
        [[ -d "$d" && "$d" != "$keep" ]] && rm -rf "$d"
    done
}

TEST_DATE_FILE="/opt/slideshow/test_date"   # testing only, see test-friday.sh

while true; do
    TODAY=$(date +%F)

    # Test mode: pretend it's the date in TEST_DATE_FILE. Ignored once the
    # file is older than 60 minutes, so a forgotten test reverts by itself.
    if [[ -n "$(find "$TEST_DATE_FILE" -mmin -60 2>/dev/null)" ]]; then
        _t="$(head -c 10 "$TEST_DATE_FILE")"
        if [[ "$_t" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] && date -d "$_t" >/dev/null 2>&1; then
            TODAY="$_t"
            echo "[display] TEST MODE: pretending today is $TODAY"
        fi
    fi

    # Dates whose photos to show today. Friday (%u == 5): Fri, Sat, Sun.
    DATES="$TODAY"
    if [[ "$(date -d "$TODAY" +%u)" == 5 ]]; then
        DATES="$TODAY,$(date -d "$TODAY +1 day" +%F),$(date -d "$TODAY +2 day" +%F)"
    fi

    # Is today a skipped date?
    IS_SKIPPED=$(python3 -c "
import json
try:
    with open('$STATE') as f: s=json.load(f)
    print('yes' if '$TODAY' in s.get('skipped_dates', []) else 'no')
except Exception:
    print('no')
" 2>/dev/null)

    TARGETS=()
    if [[ "$IS_SKIPPED" == "yes" ]]; then
        # Skipped date -> black screen all day
        TARGETS=("$BLACK_IMG")
    else
        # Date-driven: find the photo(s) whose filename is the date
        # (e.g. 2026-03-14.jpg for 2026-03-14), in DATES order.
        # If none matches -> black.
        # Special case: if NO photos exist at all yet, show the test image
        # so first boot confirms the screen works.
        mapfile -t PICKS < <(python3 -c "
import json, os
dates='$DATES'.split(',')
try:
    with open('$STATE') as f: s=json.load(f)
    imgs = s.get('images', [])
except Exception:
    imgs = []

# match files named exactly each date, any image extension
found=False
for day in dates:
    for name in imgs:
        if os.path.splitext(name)[0]==day:
            print('PHOTO:'+name)
            found=True
            break

if not found:
    print('TEST' if not imgs else 'BLACK')
" 2>/dev/null)

        for pick in "${PICKS[@]}"; do
            case "$pick" in
                PHOTO:*)
                    f="$IMG_DIR/${pick#PHOTO:}"
                    [[ -f "$f" ]] && TARGETS+=("$f")
                    ;;
                TEST)
                    [[ -f "$TEST_IMG" ]] && TARGETS+=("$TEST_IMG")
                    ;;
            esac
        done
        (( ${#TARGETS[@]} > 0 )) || TARGETS=("$BLACK_IMG")
    fi

    # If a black image was requested but we never managed to generate one,
    # use xsetroot to paint the root window black as a fallback.
    if [[ "${TARGETS[0]}" == "$BLACK_IMG" && ! -f "$BLACK_IMG" ]]; then
        stop_viewers_except ""
        VIEWER_PID=""
        command -v xsetroot >/dev/null && xsetroot -solid black
        LAST_SHOWN="black-fallback-$TODAY"
        sleep 60
        continue
    fi

    # Relaunch if the viewer has died (so a crash can't leave the screen stuck)
    if [[ -n "$VIEWER_PID" ]] && ! kill -0 "$VIEWER_PID" 2>/dev/null; then
        echo "[display] viewer stopped; restarting it"
        LAST_SHOWN=""; VIEWER_PID=""
    fi

    # Only (re)launch the viewer if what we should show has changed
    KEY="$TODAY|${TARGETS[*]}"
    if [[ "$KEY" != "$LAST_SHOWN" ]]; then
        show "$TODAY" "${TARGETS[@]}"
        LAST_SHOWN="$KEY"
    fi

    # Re-check once a minute so a midnight rollover flips to/from black
    # even if the cron restart hasn't fired yet.
    sleep 60
done
