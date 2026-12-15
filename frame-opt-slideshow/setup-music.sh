#!/bin/bash
# Background music for the frame: plays everything in /opt/slideshow/music
# on a loop through HDMI, as a systemd service (slideshow-music.service).
#
# Run as root, giving the download link in single quotes:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/setup-music.sh | bash -s 'https://...link...'
# Without a link it just (re)installs the service for files already in the folder.
#
# Volume: edit Environment=VOLUME=... in /etc/systemd/system/slideshow-music.service
#         (100 = normal, up to 150 = boosted), then: systemctl restart slideshow-music
# Stop:   systemctl disable --now slideshow-music
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

MUSIC_DIR="/opt/slideshow/music"
SERVICE="/etc/systemd/system/slideshow-music.service"
URL="${1:-}"

# The frame's desktop user (same one the slideshow runs as)
USER_NAME="$(sed -n 's/^User=//p' /etc/systemd/system/slideshow-display.service 2>/dev/null | head -n1)"
USER_NAME="${USER_NAME:-root}"

if ! command -v mpv >/dev/null; then
    echo "Installing mpv (one time; waits if another install is running)..."
    APT="apt-get -o DPkg::Lock::Timeout=900"
    DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends mpv >/dev/null 2>&1 \
        || { $APT update -qq >/dev/null 2>&1 || true
             DEBIAN_FRONTEND=noninteractive $APT install -y --no-install-recommends mpv; }
fi

mkdir -p "$MUSIC_DIR"
if [[ -n "$URL" ]]; then
    name="$(printf '%s' "$URL" | sed -n 's/.*[?&]fn=[^&]*\(\.[A-Za-z0-9]\{2,4\}\)$/\1/p')"
    out="$MUSIC_DIR/music${name:-.m4a}"
    echo "Downloading to $out ..."
    curl -fL --retry 3 -o "$out.part" "$URL"
    size=$(stat -c %s "$out.part")
    if (( size < 1000000 )); then
        echo "Download is only $size bytes, so it's probably an error page, not music. The link may have expired."
        rm -f "$out.part"; exit 1
    fi
    mv "$out.part" "$out"
    echo "Saved $(( size / 1024 / 1024 )) MB."
fi
chown -R "$USER_NAME" "$MUSIC_DIR"

ls "$MUSIC_DIR"/* >/dev/null 2>&1 || { echo "No music files in $MUSIC_DIR yet. Run again with a link."; exit 1; }

curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/music.sh -o /opt/slideshow/music.sh
chmod 755 /opt/slideshow/music.sh

cat > "$SERVICE" <<EOF
[Unit]
Description=Slideshow background music (loops $MUSIC_DIR)
After=sound.target network.target

[Service]
Type=simple
User=$USER_NAME
SupplementaryGroups=audio
Environment=VOLUME=100
ExecStart=/opt/slideshow/music.sh
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

systemctl daemon-reload
systemctl enable slideshow-music.service >/dev/null 2>&1
systemctl restart slideshow-music.service
sleep 3
if systemctl is-active --quiet slideshow-music.service; then
    echo "Music is playing on a loop, and will start again on every boot."
else
    echo "WARNING: music service isn't running. Details:"
    journalctl -u slideshow-music -n 15 --no-pager
    exit 1
fi
