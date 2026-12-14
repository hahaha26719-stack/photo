#!/bin/bash
# Temporarily make the frame act like it's the coming Friday (or a date you give).
# Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/test-friday.sh | bash
#   ... | bash -s 2026-12-25      # test a specific date instead
# Revert:
#   rm -f /opt/slideshow/test_date && systemctl restart slideshow-display.service
# Test mode also ends by itself after 60 minutes.
# Only switches test mode on; it does not install anything (use install.sh for updates).
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

TEST_FILE="/opt/slideshow/test_date"

day="${1:-$(date -d friday +%F)}"   # 'friday' = today if Friday, else the next one
date -d "$day" >/dev/null 2>&1 || { echo "Bad date: $day"; exit 1; }
echo "$day" > "$TEST_FILE"
chmod 644 "$TEST_FILE"

systemctl restart slideshow-display.service
echo "TEST MODE ON: frame now acts like $day ($(date -d "$day" +%A)). Ends by itself in 60 minutes."
echo "Revert now with:"
echo "  rm -f $TEST_FILE && systemctl restart slideshow-display.service"
