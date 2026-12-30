#!/usr/bin/env bash
# Decides what to show full-screen. Each day's slide is built from the blank template
# + /opt/slideshow/slides/sponsors.json (edit that, or use the web page's Sponsors
# tab, and the screen updates within a minute). Without the slide data it falls back
# to the pictures in images/ named for the date, as before:
#   - If TODAY is a scheduled skip date  -> show a BLACK screen.
#   - If TODAY is a Friday               -> flip Friday's, Saturday's and
#                                           Sunday's photos every 3 seconds,
#                                           with a pop-out / slide / pop-in transition (fader.py).
#   - Otherwise                          -> show the photo named for today's date.
#   - Video day (videos/YYYY-MM-DD.mp4)  -> video, then the picture for as long
#                                           as the video, repeating; no music.
# A small label at the bottom shows the day (Saturday = "Shabbos"); on Friday,
# Shabbos's and Sunday's photos say "Friday · Picture for Shabbos, December 19".
# Runs as the desktop user under X.

STATE="/opt/slideshow/state.json"
IMG_DIR="/opt/slideshow/images"
BLACK_IMG="/opt/slideshow/black.png"
TEST_IMG="/opt/slideshow/test.png"
FLIP_SECONDS=3    # Friday: seconds each photo stays up
PAGE_SECONDS=8    # other days: seconds each slide stays up when a day's names need 2+ slides

export DISPLAY=:0
# mpv/SDL want a private per-user runtime folder (silences "XDG_RUNTIME_DIR is invalid")
if [[ -z "${XDG_RUNTIME_DIR:-}" || ! -d "$XDG_RUNTIME_DIR" ]]; then
    export XDG_RUNTIME_DIR="/tmp/runtime-$(id -u)"
    mkdir -p "$XDG_RUNTIME_DIR" && chmod 700 "$XDG_RUNTIME_DIR"
fi

# Only one copy may drive the screen. Two copies would each start a viewer and
# kill the other's, so the picture keeps going on and off. A second copy waits
# here until the first exits. (Locks the /opt/slideshow folder, which every
# user can open and whose inode doesn't change when display.sh is updated.)
exec 9</opt/slideshow
if ! flock -n 9; then
    echo "[display] another display.sh is already running; waiting for it to exit"
    flock 9
fi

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

TRANSITION_SECONDS=1.4                  # Friday: pop-out, slide, pop-in length (0 = instant switch)
DAY_LABEL=no                            # weekday label at the bottom of each photo (the new slides
                                        # already show the date); "yes" turns it back on
FADER="/opt/slideshow/fader.py"         # fullscreen Friday viewer with the transition (pygame)
FRAMES_ROOT="/dev/shm/slideshow-frames" # labeled copies live in RAM, not on the SD card
VIEWER_PID=""

# Python that has Pillow (system python3, else the web app's venv).
PY_PIL="python3"
for _py in /usr/bin/python3 /opt/slideshow/venv/bin/python; do
    if [[ -x "$_py" ]] && "$_py" -c "import PIL" 2>/dev/null; then PY_PIL="$_py"; break; fi
done

# render TODAY FILE... -> writes a labeled copy of each file into a fresh dir
# and prints the paths in order. A small label near the bottom (in the empty
# band under the gold ornament) shows the day, in the slides' navy serif.
# Saturday is called "Shabbos". On Friday, Shabbos's/Sunday's photo says
# "Friday · Picture for Shabbos, December 19".
render() {
    local out="$FRAMES_ROOT/$(date +%s%N)"
    DAY_LABEL="$DAY_LABEL" "$PY_PIL" - "$1" "$out" "${@:2}" <<'PYRENDER'
import sys, os, datetime
from PIL import Image, ImageDraw, ImageFont, ImageStat

today = datetime.date.fromisoformat(sys.argv[1])
out, srcs = sys.argv[2], sys.argv[3:]
os.makedirs(out, exist_ok=True)

LABEL_Y = 0.912     # label centre, as a fraction of image height
NAVY = (4, 19, 42)  # same navy as the slide text

def load_font(size):
    for p in ("/usr/share/fonts/truetype/liberation2/LiberationSerif-Italic.ttf",
              "/usr/share/fonts/truetype/liberation/LiberationSerif-Italic.ttf",
              "/usr/share/fonts/truetype/liberation2/LiberationSerif-Regular.ttf",
              "/usr/share/fonts/truetype/liberation/LiberationSerif-Regular.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf",
              "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"):
        try:
            return ImageFont.truetype(p, size)
        except Exception:
            pass
    try:
        return ImageFont.load_default(size)
    except TypeError:
        return ImageFont.load_default()

def day_name(d):
    return "Shabbos" if d.weekday() == 5 else d.strftime("%A")

def label_for(src):
    if os.environ.get("DAY_LABEL", "no") != "yes":
        return None
    base = os.path.splitext(os.path.basename(src))[0]
    try:
        d = datetime.date.fromisoformat(base)
    except ValueError:
        return None                      # black / test image: no label
    if today.weekday() == 4 and d != today:   # Friday showing Shabbos/Sunday
        return f"{day_name(today)}  \u00b7  Picture for {day_name(d)}, {d.strftime('%B')} {d.day}"
    return day_name(today)

for i, src in enumerate(srcs):
    im = Image.open(src).convert("RGB")
    text = label_for(src)
    if text:
        W, H = im.size
        f = load_font(max(18, H // 27))
        ov = Image.new("RGBA", im.size, (0, 0, 0, 0))
        d = ImageDraw.Draw(ov)
        b = d.textbbox((0, 0), text, font=f)
        tw, th = b[2] - b[0], b[3] - b[1]
        x = (W - tw) // 2 - b[0]
        y = int(H * LABEL_Y) - th // 2 - b[1]
        # navy on light backgrounds (the slides); cream on dark photos
        region = im.crop(((W - tw) // 2, y + b[1], (W + tw) // 2, y + b[3])).convert("L")
        color = NAVY if ImageStat.Stat(region).mean[0] > 110 else (251, 247, 236)
        d.text((x, y), text, font=f, fill=color + (225,))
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
# so the screen never flashes black between pictures. The Friday viewer
# needs a few seconds to prepare; it creates $READY_FILE once it's drawing.
# Returns 1 if the new viewer died during start-up (old one stays on screen).
READY_FILE="$FRAMES_ROOT/.viewer-ready"
start_viewer() {
    mkdir -p "$FRAMES_ROOT"
    rm -f "$READY_FILE"
    FADER_READY_FILE="$READY_FILE" "$@" &
    local new=$!
    if [[ "$*" == *"$FADER"* ]]; then
        local w=0
        while [[ ! -e "$READY_FILE" ]] && kill -0 "$new" 2>/dev/null && (( w < 90 )); do
            sleep 0.5; w=$((w + 1))
        done
        sleep 0.5
    else
        sleep 3
    fi
    if ! kill -0 "$new" 2>/dev/null; then
        echo "[display] viewer exited early: $1"
        return 1
    fi
    stop_viewers_except "$new"
    VIEWER_PID=$new
}

# exec: the background job's PID must be feh itself, or start_viewer's
# cleanup would see the new feh as "old" and kill it.
feh_cmd() {
    exec feh --fullscreen --no-menus --hide-pointer --zoom fill --borderless "$@"
}

# show TODAY FILE...  — one file: show it with its label. Several files
# (Friday): hold each FLIP_SECONDS, animated transition between them, loop.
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
    elif fader_ok && start_viewer /usr/bin/python3 "$FADER" "${HOLD:-$FLIP_SECONDS}" "$TRANSITION_SECONDS" "${pics[@]}"; then
        :
    else
        echo "[display] Friday viewer unavailable; plain flip"
        start_viewer feh_cmd --slideshow-delay "${HOLD:-$FLIP_SECONDS}" "${pics[@]}"
    fi

    # drop labeled copies from earlier days (the viewer has today's loaded)
    local d keep
    keep="$(dirname "${pics[0]}")"
    for d in "$FRAMES_ROOT"/*; do
        [[ -d "$d" && "$d" != "$keep" ]] && rm -rf "$d"
    done
}

VID_DIR="/opt/slideshow/videos"            # scheduled videos: YYYY-MM-DD.mp4
MUSIC_SOCK="/tmp/slideshow-music.sock"     # background music player's control socket
NEXT_VIDEO_AT=0

# find_video DATE -> path of the video scheduled for DATE, if any
find_video() {
    local ext
    for ext in mp4 mkv mov webm m4v MP4 MOV; do
        [[ -f "$VID_DIR/$1.$ext" ]] && { echo "$VID_DIR/$1.$ext"; return 0; }
    done
    return 1
}

# music_pause yes|no -> pause/resume the background music (slideshow-music.service)
music_pause() {
    [[ -S "$MUSIC_SOCK" ]] || return 0
    python3 -c "
import json, socket, sys
c = socket.socket(socket.AF_UNIX); c.settimeout(2); c.connect(sys.argv[1])
c.sendall((json.dumps({'command': ['set_property', 'pause', sys.argv[2] == 'yes']}) + '\n').encode())
" "$MUSIC_SOCK" "$1" >/dev/null 2>&1 || true
}

# play_video FILE -> plays it full screen on top of the picture (blocking).
# Sets VIDEO_SECONDS to how long it ran. The picture viewer is paused
# meanwhile so it doesn't take CPU from the video.
play_video() {
    local t0 rc
    t0=$(date +%s)
    echo "[display] Playing video: $1"
    [[ -n "$VIEWER_PID" ]] && kill -STOP "$VIEWER_PID" 2>/dev/null
    mpv --vo=xv,gpu --fs --no-border --geometry=0:0 --ontop --no-terminal --really-quiet --ao=alsa --scale=bilinear --dscale=bilinear --dither=no \
        --correct-downscaling=no --linear-downscaling=no --sigmoid-upscaling=no \
        --no-osc --no-input-default-bindings --cursor-autohide=always \
        --hwdec=no --vd-lavc-threads=4 --vd-lavc-skiploopfilter=all \
        --framedrop=decoder+vo --video-sync=audio "$1"
    rc=$?
    [[ -n "$VIEWER_PID" ]] && kill -CONT "$VIEWER_PID" 2>/dev/null
    VIDEO_SECONDS=$(( $(date +%s) - t0 ))
    echo "[display] Video ended after ${VIDEO_SECONDS}s (exit $rc)"
    return $rc
}

SLIDES_DIR="/opt/slideshow/slides"         # template + sponsors.json: the frame builds each day's slide
SLIDES_CACHE="$SLIDES_DIR/cache"

# Python for the slide builder: the web app's venv (has Pillow + the Hebrew calendar) if it can
SLIDE_PY="python3"
for _py in /opt/slideshow/venv/bin/python /usr/bin/python3; do
    if [[ -x "$_py" ]] && "$_py" -c "import PIL" 2>/dev/null; then SLIDE_PY="$_py"; break; fi
done

# built_slide DATE -> path of that date's slide, built from template + sponsors.json.
# Rebuilt only when the data, the template or the builder changed. Prints nothing
# (so the old pictures are used) if the slide data isn't installed or building fails.
built_slide() {
    local d="$1" out="$SLIDES_CACHE/$1.jpg" src
    [[ -f "$SLIDES_DIR/make_slides.py" && -f "$SLIDES_DIR/sponsors.json" && -f "$SLIDES_DIR/template_blank.jpg" ]] || return 0
    if [[ -f "$out" ]]; then
        for src in sponsors.json template_blank.jpg make_slides.py divider.png; do
            [[ "$SLIDES_DIR/$src" -nt "$out" ]] && { rm -f "$out"; break; }
        done
    fi
    if [[ ! -f "$out" ]]; then
        mkdir -p "$SLIDES_CACHE"
        if ! nice -n 5 "$SLIDE_PY" "$SLIDES_DIR/make_slides.py" --date "$d" --out "$out" >/dev/null 2>>/var/log/slideshow/display-error.log; then
            echo "[display] couldn't build the slide for $d; using the saved picture" >&2
            return 0
        fi
        echo "[display] built slide for $d" >&2
        # keep the cache small: drop slides built more than 2 days ago
        find "$SLIDES_CACHE" -name '????-??-??*.jpg' ! -newermt "$(date -d '2 days ago' +%F)" -delete 2>/dev/null
    fi
    echo "$out"
    ls "$SLIDES_CACHE/${d}"_[0-9].jpg 2>/dev/null | sort -V     # more slides for a day with many names
}

TEST_DATE_FILE="/opt/slideshow/test_date"   # testing only, see test-friday.sh

# Settings saved from the web page (FLIP_SECONDS=, TRANSITION_SECONDS=; numbers only)
SETTINGS_FILE="/opt/slideshow/settings.conf"
if [[ -f "$SETTINGS_FILE" ]]; then
    while IFS='=' read -r _k _v; do
        [[ "$_k" == DAY_LABEL && "$_v" =~ ^(yes|no)$ ]] && { DAY_LABEL="$_v"; continue; }
        [[ "$_v" =~ ^[0-9]+(\.[0-9]+)?$ ]] || continue
        case "$_k" in
            FLIP_SECONDS) FLIP_SECONDS="$_v" ;;
            TRANSITION_SECONDS) TRANSITION_SECONDS="$_v" ;;
        esac
    done < "$SETTINGS_FILE"
fi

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
    BUILT=()
    if [[ "$IS_SKIPPED" != "yes" ]]; then
        for _d in ${DATES//,/ }; do
            while IFS= read -r _p; do
                [[ -n "$_p" && -f "$_p" ]] && BUILT+=("$_p")
            done < <(built_slide "$_d")
        done
    fi
    if [[ "$IS_SKIPPED" == "yes" ]]; then
        # Skipped date -> black screen all day
        TARGETS=("$BLACK_IMG")
    elif (( ${#BUILT[@]} > 0 )); then
        # Slides built from the template + sponsors.json
        TARGETS=("${BUILT[@]}")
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
    KEY="$TODAY|${TARGETS[*]}|$(stat -c %Y "${TARGETS[@]}" 2>/dev/null | tr '\n' ' ')"   # changes when a slide is rebuilt
    if [[ "$KEY" != "$LAST_SHOWN" ]]; then
        HOLD=$PAGE_SECONDS; [[ "$DATES" == *,* ]] && HOLD=$FLIP_SECONDS
        show "$TODAY" "${TARGETS[@]}"
        LAST_SHOWN="$KEY"
    fi

    # Video day (a video named for today is in $VID_DIR): no music all day;
    # play the video, then show the picture for as long as the video ran,
    # then the video again, and so on.
    VIDEO=""
    [[ "$IS_SKIPPED" != "yes" ]] && VIDEO="$(find_video "$TODAY")"
    if [[ -n "$VIDEO" ]] && command -v mpv >/dev/null; then
        now=$(date +%s)
        if (( now >= NEXT_VIDEO_AT )); then
            if play_video "$VIDEO" && (( VIDEO_SECONDS >= 5 )); then
                NEXT_VIDEO_AT=$(( $(date +%s) + VIDEO_SECONDS ))
                echo "[display] Picture for ${VIDEO_SECONDS}s, then the video again"
            else
                echo "[display] video didn't play properly; trying again in 30 seconds"
                NEXT_VIDEO_AT=$(( $(date +%s) + 30 ))
            fi
            continue
        fi
        left=$(( NEXT_VIDEO_AT - now ))
        (( left > 60 )) && left=60
        sleep "$left"
        continue
    fi
    [[ -n "$VIDEO" ]] && echo "[display] video scheduled but mpv isn't installed"
    NEXT_VIDEO_AT=0

    # Re-check once a minute so a midnight rollover flips to/from black
    # even if the cron restart hasn't fired yet.
    sleep 60
done
