#!/bin/bash
# Run as root on the frame. Installs dayshow and removes the midnight "next" cron.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
install -m 755 -o pi -g pi "$here/dayshow.sh" /home/pi/dayshow.sh
install -m 644 "$here/dayshow.service" /etc/systemd/system/dayshow.service
crontab -u pi -l 2>/dev/null | grep -v '/tmp/frame_ctl' | crontab -u pi - || true
systemctl daemon-reload
systemctl enable --now dayshow.service
echo "dayshow installed; midnight 'next' cron removed."
