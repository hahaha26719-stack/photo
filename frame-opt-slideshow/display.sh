#!/usr/bin/env bash
# Reads state.json and decides what to show full-screen with feh:
#   - If TODAY is a scheduled skip date  -> show a BLACK screen.
#   - If TODAY is a Friday               -> flip Friday's, Saturday's and
#                                           Sunday's photos every 5 seconds,
#                                           with a crossfade between them.
#   - Otherwise                          -> show the photo named for today's date.
# A small label at the top shows the weekday; on Friday, Saturday's and
# Sunday's photos say "Friday · Picture for Saturday, December 19".
# Runs as the desktop user under X.

STATE="/opt/slideshow/state.json"
IMG_DIR="/opt/slideshow/images"
BLACK_IMG="/opt/slideshow/black.png"
TEST_IMG="/opt/slideshow/test.png"
FLIP_SECONDS=5    # Friday: seconds each photo stays up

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

FADE_FRAMES=8                          # Friday: in-between frames per crossfade (0 = no fade)
FADE_STEP=0.1                          # Friday: seconds per in-between frame
FRAMES_ROOT="/dev/shm/slideshow-frames" # rendered frames live in RAM, not on the SD card
FEH_PID=""
DRIVER_PID=""

# render TODAY FILE... -> writes labeled frames (plus crossfade frames when
# there are several files) into a fresh dir and prints them in play order.
# Label at the top: the weekday. On Friday, for Saturday's/Sunday's photo:
# "Friday · Picture for Saturday, December 19".
render() {
    local out="$FRAMES_ROOT/$(date +%s%N)"
    python3 - "$1" "$out" "$FADE_FRAMES" "${@:2}" <<'PYRENDER'
import sys, os, datetime
from PIL import Image, ImageDraw, ImageFont

today = datetime.date.fromisoformat(sys.argv[1])
out, nfade, srcs = sys.argv[2], int(sys.argv[3]), sys.argv[4:]
os.makedirs(out, exist_ok=True)

def load_font(size):
    for p in ("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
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

def labeled(src, size=None):
    im = Image.open(src).convert("RGB")
    if size and im.size != size:
        im = im.resize(size)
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
    return im

holds = []
for src in srcs:
    holds.append(labeled(src, holds[0].size if holds else None))

n = len(holds)
for i, im in enumerate(holds):
    p = os.path.join(out, f"h{i}.jpg")
    im.save(p, quality=90)
    print(p)
    if n > 1:
        nxt = holds[(i + 1) % n]
        for k in range(1, nfade + 1):
            p = os.path.join(out, f"h{i}f{k}.jpg")
            Image.blend(im, nxt, k / (nfade + 1)).save(p, quality=85)
            print(p)
PYRENDER
}

# Name of the image feh is showing (feh's window title is set to "%n").
feh_title() {
    xwininfo -root -tree 2>/dev/null | awk -F'"' 'index($0, "(\"feh\"") {print $2; exit}'
}

# start_feh ARGS... -> start the new feh first, then remove the old one,
# so the screen never flashes black between pictures.
start_feh() {
    feh \
        --fullscreen \
        --no-menus \
        --hide-pointer \
        --zoom fill \
        --borderless \
        --title "%n" \
        "$@" &
    local new=$!
    sleep 1.5
    local p
    for p in $(pgrep -u "$(id -u)" -x feh); do
        [[ "$p" != "$new" ]] && kill "$p" 2>/dev/null
    done
    FEH_PID=$new
}

stop_driver() {
    if [[ -n "$DRIVER_PID" ]]; then
        pkill -P "$DRIVER_PID" 2>/dev/null
        kill "$DRIVER_PID" 2>/dev/null
        DRIVER_PID=""
    fi
}

# drive FEH_PID FRAME... -> holds each hN.jpg for FLIP_SECONDS, then steps
# through the crossfade frames to the next one. Re-syncs on every hold
# using feh's window title, so a missed step can't leave a half-faded frame up.
drive() {
    local pid="$1"; shift
    local frames=("$@") n=$# holds=() i
    for i in "${!frames[@]}"; do
        [[ "$(basename "${frames[$i]}")" =~ ^h[0-9]+\.jpg$ ]] && holds+=("$i")
    done
    local h=0 idx want tries next steps s
    while kill -0 "$pid" 2>/dev/null; do
        idx="${holds[$h]}"
        want="$(basename "${frames[$idx]}")"
        tries=0
        while [[ "$(feh_title)" != "$want" ]] && (( tries < n + 2 )); do
            kill -USR1 "$pid" 2>/dev/null; sleep 0.4; tries=$((tries + 1))
        done
        sleep "$FLIP_SECONDS"
        next=$(( (h + 1) % ${#holds[@]} ))
        steps=$(( (holds[next] - idx + n) % n ))
        for (( s = 0; s < steps; s++ )); do
            kill -USR1 "$pid" 2>/dev/null
            sleep "$FADE_STEP"
        done
        h=$next
    done
}

# show TODAY FILE...  — one file: show it with its label. Several files
# (Friday): flip through them every FLIP_SECONDS with a crossfade, looping.
show() {
    local today="$1"; shift
    stop_driver
    echo "[display] Showing: $*"

    local frames=() holds=() f
    mapfile -t frames < <(render "$today" "$@")
    if (( ${#frames[@]} == 0 )); then
        echo "[display] label render failed; showing photos without labels"
        frames=("$@"); holds=("$@")
    else
        for f in "${frames[@]}"; do
            [[ "$(basename "$f")" =~ ^h[0-9]+\.jpg$ ]] && holds+=("$f")
        done
    fi

    if (( ${#holds[@]} == 1 )); then
        start_feh "${holds[0]}"
    elif (( FADE_FRAMES > 0 && ${#frames[@]} > ${#holds[@]} )) && command -v xwininfo >/dev/null; then
        start_feh "${frames[@]}"
        drive "$FEH_PID" "${frames[@]}" &
        DRIVER_PID=$!
    else
        # no xwininfo to keep the fade in sync: plain flip, no fade
        start_feh --slideshow-delay "$FLIP_SECONDS" "${holds[@]}"
    fi

    # drop frames from earlier days (feh has the current ones loaded)
    local d keep
    keep="$(dirname "${frames[0]}")"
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
        stop_driver
        pkill -x feh 2>/dev/null
        command -v xsetroot >/dev/null && xsetroot -solid black
        LAST_SHOWN="black-fallback-$TODAY"
        sleep 60
        continue
    fi

    # Only (re)launch feh if what we should show has changed
    KEY="$TODAY|${TARGETS[*]}"
    if [[ "$KEY" != "$LAST_SHOWN" ]]; then
        show "$TODAY" "${TARGETS[@]}"
        LAST_SHOWN="$KEY"
    fi

    # Re-check once a minute so a midnight rollover flips to/from black
    # even if the cron restart hasn't fired yet.
    sleep 60
done
