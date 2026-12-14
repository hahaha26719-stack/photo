#!/bin/bash
# Temporarily make the frame act like it's the coming Friday (or a date you give).
# Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/test-friday.sh | bash
#   ... | bash -s 2026-12-25      # test a specific date instead
# Revert:
#   rm -f /opt/slideshow/test_date && systemctl restart slideshow-display.service
# Test mode also ends by itself after 60 minutes.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

DISPLAY_SH="/opt/slideshow/display.sh"
TEST_FILE="/opt/slideshow/test_date"

# Make sure the Friday-flip display.sh (with test-mode support) is installed.
if ! grep -q TEST_DATE_FILE "$DISPLAY_SH" 2>/dev/null; then
    echo "Installing the Friday-flip display.sh first..."
    curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/install.sh | bash
fi

day="${1:-$(date -d friday +%F)}"   # 'friday' = today if Friday, else the next one
date -d "$day" >/dev/null 2>&1 || { echo "Bad date: $day"; exit 1; }
echo "$day" > "$TEST_FILE"
chmod 644 "$TEST_FILE"

systemctl restart slideshow-display.service
sleep 8
echo "TEST MODE ON: frame now acts like $day ($(date -d "$day" +%A)). Ends by itself in 60 minutes."
grep '\[display\]' /var/log/slideshow/display.log | tail -n 2 || true
echo
echo "Revert now with:"
echo "  rm -f $TEST_FILE && systemctl restart slideshow-display.service"
