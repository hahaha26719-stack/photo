#!/bin/bash
# Make the frame build each day's slide itself, from a blank template + sponsors.json.
# Run as root on the frame:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install-slides.sh | bash
#
# What it does:
#   - puts make_slides.py, template_blank.jpg, divider.png in /opt/slideshow/slides
#   - puts sponsors.json there ONLY if there isn't one yet (your edits are kept)
#   - installs the slide font (fonts-liberation2) and the Hebrew calendar (pyluach) if missing
#   - updates display.sh (builds the slide) and the web page (Tools -> Edit sponsors)
#   - builds today's slide once to check everything works
# Change sponsors: web page Tools -> "Edit sponsors", or edit /opt/slideshow/slides/sponsors.json
# Undo: rm -rf /opt/slideshow/slides  (the frame goes back to the pictures in images/)
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

REPO="hahaha26719-stack/photo"
DIR=/opt/slideshow
SL=$DIR/slides
[[ -f "$DIR/display.sh" ]] || { echo "$DIR/display.sh not found; this is for the /opt/slideshow frame."; exit 1; }

ref="$(curl -fsSL "https://api.github.com/repos/$REPO/commits/main" 2>/dev/null \
        | sed -n 's/^  "sha": "\([0-9a-f]\{40\}\)".*/\1/p' | head -n1)"
ref="${ref:-main}"
RAW="https://raw.githubusercontent.com/$REPO/$ref"
echo "Using version ${ref:0:7}"

owner="$(stat -c %U "$DIR/display.sh")"; group="$(stat -c %G "$DIR/display.sh")"
APT="apt-get -o DPkg::Lock::Timeout=900"

# 1. builder + template
mkdir -p "$SL/cache"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
for f in make_slides.py template_blank.jpg divider.png sponsors.json; do
    curl -fsSL "$RAW/slides/$f" -o "$tmp/$f"
done
python3 -m py_compile "$tmp/make_slides.py"
install -m 644 "$tmp/make_slides.py" "$tmp/template_blank.jpg" "$tmp/divider.png" "$SL/"
if [[ -f "$SL/sponsors.json" ]]; then
    echo "Keeping your sponsors.json (not overwritten)."
else
    install -m 644 "$tmp/sponsors.json" "$SL/sponsors.json"
    echo "Installed sponsors.json (from the spreadsheet)."
fi

# 2. font
if ! ls /usr/share/fonts/truetype/liberation*/LiberationSerif-Regular.ttf >/dev/null 2>&1; then
    echo "Installing the slide font (one time)..."
    DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends fonts-liberation2 >/dev/null 2>&1 \
        || DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends fonts-liberation >/dev/null 2>&1 \
        || echo "NOTE: couldn't install the font; slides will use a fallback font."
fi

# 3. Python with Pillow + the Hebrew calendar (the web app's venv)
PY=/opt/slideshow/venv/bin/python
if [[ -x "$PY" ]]; then
    "$PY" -c "import pyluach" 2>/dev/null || { echo "Installing the Hebrew calendar (pyluach)..."; "$PY" -m pip install -q pyluach \
        || echo "NOTE: couldn't install pyluach; slides will have no Hebrew date or month sponsor."; }
else
    PY=python3
    echo "NOTE: no /opt/slideshow/venv; using python3 (needs python3-pil; Hebrew dates need pyluach)."
fi
chown -R "$owner:$group" "$SL"

# 4. display.sh (+ music.sh etc.) and the web page
curl -fsSL "$RAW/frame-opt-slideshow/install.sh" | bash
if [[ -f "$DIR/extras.py" ]]; then
    curl -fsSL "$RAW/frame-opt-slideshow/extras.py" -o "$tmp/extras.py"
    python3 -m py_compile "$tmp/extras.py"
    install -m 644 -o "$owner" -g "$group" "$tmp/extras.py" "$DIR/extras.py"
    systemctl stop slideshow-web.service 2>/dev/null || true      # starts again on the next visit
    echo "Web page updated: Tools -> Edit sponsors."
fi

# 5. check: build today's slide as the frame's user
today=$(date +%F)
if sudo -u "$owner" "$PY" "$SL/make_slides.py" --date "$today" --out "$SL/cache/$today.jpg"; then
    echo "Built today's slide: $SL/cache/$today.jpg"
else
    echo "WARNING: couldn't build today's slide; the frame keeps showing the pictures in images/."
fi
systemctl restart slideshow-display.service
echo "Done. The screen now shows slides built from $SL/sponsors.json."
