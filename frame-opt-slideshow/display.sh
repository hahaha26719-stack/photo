#!/usr/bin/env bash
# Reads state.json and decides what to show full-screen with feh:
#   - If TODAY is a scheduled skip date  -> show a BLACK screen.
#   - If TODAY is a Friday               -> flip Friday's, Saturday's and
#                                           Sunday's photos every 10 seconds.
#   - Otherwise                          -> show the photo named for today's date.
# Runs as the desktop user under X.

STATE="/opt/slideshow/state.json"
IMG_DIR="/opt/slideshow/images"
BLACK_IMG="/opt/slideshow/black.png"
TEST_IMG="/opt/slideshow/test.png"
FLIP_SECONDS=10   # Friday: seconds per photo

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

# show FILE...  — one file: show it. Several files: feh flips through them
# every FLIP_SECONDS and loops (feh keeps the command-line order).
show() {
    # Kill any existing feh so only one image is on screen
    pkill -x feh 2>/dev/null
    sleep 0.3
    echo "[display] Showing: $*"
    local extra=()
    (( $# > 1 )) && extra=(--slideshow-delay "$FLIP_SECONDS")
    feh \
        --fullscreen \
        --no-menus \
        --hide-pointer \
        --zoom fill \
        --borderless \
        "${extra[@]}" \
        "$@" &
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
        pkill -x feh 2>/dev/null
        command -v xsetroot >/dev/null && xsetroot -solid black
        LAST_SHOWN="black-fallback-$TODAY"
        sleep 60
        continue
    fi

    # Only (re)launch feh if what we should show has changed
    KEY="$TODAY|${TARGETS[*]}"
    if [[ "$KEY" != "$LAST_SHOWN" ]]; then
        show "${TARGETS[@]}"
        LAST_SHOWN="$KEY"
    fi

    # Re-check once a minute so a midnight rollover flips to/from black
    # even if the cron restart hasn't fired yet.
    sleep 60
done
