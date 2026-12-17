#!/bin/bash
# Adds the new features to the slideshow web page (a "Tools" page at /tools).
# Run as root on the frame:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install-web.sh | bash
#
# What it does:
#   - runs install.sh (latest display.sh + music.sh)
#   - asks you for two passwords (site password + trust password) the first time
#   - adds auth.py (login) and extras.py next to app.py and plugs them in (backup: app.py.bak-before-tools)
#   - lets the web user restart the slideshow/music services, and nothing else
#     (/etc/sudoers.d/slideshow-web)
#   - installs ffmpeg if missing (for converting videos)
# Change the passwords later:  /opt/slideshow/venv/bin/python /opt/slideshow/auth.py set
# Undo: restore app.py.bak-before-tools, delete /etc/sudoers.d/slideshow-web
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

REPO="hahaha26719-stack/photo"
DIR=/opt/slideshow
[[ -f "$DIR/app.py" ]] || { echo "$DIR/app.py not found; this is for the /opt/slideshow frame."; exit 1; }

ref="$(curl -fsSL "https://api.github.com/repos/$REPO/commits/main" 2>/dev/null \
        | sed -n 's/^  "sha": "\([0-9a-f]\{40\}\)".*/\1/p' | head -n1)"
ref="${ref:-main}"
BASE="https://raw.githubusercontent.com/$REPO/$ref/frame-opt-slideshow"
echo "Using version ${ref:0:7}"

# who runs the web page
WEB_USER="$(sed -n 's/^User=//p' /etc/systemd/system/slideshow-web.service | head -n1)"
WEB_USER="${WEB_USER:-$(stat -c %U "$DIR/app.py")}"

tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
curl -fsSL "$BASE/extras.py"    -o "$tmp/extras.py"
curl -fsSL "$BASE/auth.py"      -o "$tmp/auth.py"
curl -fsSL "$BASE/patch_app.py" -o "$tmp/patch_app.py"
python3 -m py_compile "$tmp/extras.py" "$tmp/auth.py" "$tmp/patch_app.py"

echo "Updating display.sh and music.sh..."
curl -fsSL "$BASE/install.sh" | bash

if ! command -v ffmpeg >/dev/null; then
    echo "Installing ffmpeg (one time; waits if another install is running)..."
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=900 install -y --no-install-recommends ffmpeg >/dev/null
fi

install -m 644 -o "$WEB_USER" -g "$(id -gn "$WEB_USER")" "$tmp/extras.py" "$DIR/extras.py"
install -m 644 -o "$WEB_USER" -g "$(id -gn "$WEB_USER")" "$tmp/auth.py" "$DIR/auth.py"

# Passwords first: the page must never go live without its login.
if [[ ! -f "$DIR/auth.json" ]]; then
    echo
    echo "Choose the two passwords for the web page:"
    "$DIR/venv/bin/python" "$DIR/auth.py" set
fi
[[ -f "$DIR/auth.json" ]] || { echo "Passwords weren't saved; stopping before the page is changed."; exit 1; }

python3 "$tmp/patch_app.py" "$DIR/app.py"
mkdir -p "$DIR/videos/library" "$DIR/audio" "$DIR/.jobs"
chown -R "$WEB_USER:$(id -gn "$WEB_USER")" "$DIR/videos" "$DIR/audio" "$DIR/.jobs"

# The web page runs as $WEB_USER. It may restart these two services, nothing more.
SUDOERS=/etc/sudoers.d/slideshow-web
cat > "$tmp/sudoers" <<EOF
$WEB_USER ALL=(root) NOPASSWD: /usr/bin/systemctl restart slideshow-display.service, /usr/bin/systemctl restart slideshow-music.service, /bin/systemctl restart slideshow-display.service, /bin/systemctl restart slideshow-music.service
EOF
visudo -cf "$tmp/sudoers" >/dev/null
install -m 440 "$tmp/sudoers" "$SUDOERS"

# Keep the web page always on (no idle shutdown, starts at boot, restarts if it crashes)
mkdir -p /etc/systemd/system/slideshow-web.service.d
printf '[Service]\nEnvironment=IDLE_TIMEOUT=315360000\nRestart=always\nRestartSec=5\n' \
    > /etc/systemd/system/slideshow-web.service.d/always-on.conf
systemctl daemon-reload
systemctl add-wants multi-user.target slideshow-web.service
systemctl restart slideshow-web.service 2>/dev/null || true
echo
echo "Done. Open the frame's page and use the new 'Tools' card, or go to /tools."
