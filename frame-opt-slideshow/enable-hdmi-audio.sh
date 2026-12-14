#!/bin/bash
# Turn on HDMI audio on an Allwinner H3 Armbian board (e.g. Banana Pi P2 Zero).
# Armbian's kernel has the HDMI sound card (sound_hdmi + i2s2) but leaves it
# switched off unless the board's device tree turns it on. This adds a tiny
# user overlay that switches both on. Needs a reboot afterwards.
#
# Run as root:
#   curl -fsSL https://raw.githubusercontent.com/hahaha26719-stack/photo/main/frame-opt-slideshow/enable-hdmi-audio.sh | bash
#
# Undo: remove "hdmi-audio" from the user_overlays= line in /boot/armbianEnv.txt
#       (a backup is saved next to it), then reboot.
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run as root."; exit 1; }

if aplay -l 2>/dev/null | grep -qi hdmi; then
    echo "HDMI audio is already on:"; aplay -l | grep -i card; exit 0
fi

SYM=/proc/device-tree/__symbols__
for n in sound_hdmi i2s2; do
    [[ -e "$SYM/$n" ]] || { echo "This kernel has no '$n' node, so HDMI audio can't be switched on with an overlay. Nothing changed."; exit 1; }
done
command -v armbian-add-overlay >/dev/null || { echo "armbian-add-overlay not found (not Armbian?). Nothing changed."; exit 1; }

if ! command -v dtc >/dev/null; then
    echo "Installing device-tree-compiler..."
    apt-get install -y device-tree-compiler >/dev/null 2>&1 \
        || { apt-get update -qq >/dev/null 2>&1; apt-get install -y device-tree-compiler >/dev/null; }
fi

cp -p /boot/armbianEnv.txt "/boot/armbianEnv.txt.bak-$(date +%Y%m%d-%H%M%S)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/hdmi-audio.dts" <<'EOF'
/dts-v1/;
/plugin/;

/ {
	compatible = "allwinner,sun8i-h3";

	fragment@0 {
		target = <&i2s2>;
		__overlay__ {
			status = "okay";
		};
	};

	fragment@1 {
		target = <&sound_hdmi>;
		__overlay__ {
			status = "okay";
		};
	};
};
EOF

armbian-add-overlay "$tmp/hdmi-audio.dts"
echo
grep -n user_overlays /boot/armbianEnv.txt || true
echo
echo "Done. Reboot to turn HDMI audio on:  reboot"
echo "After the reboot, check with:        aplay -l"
echo "Then test a sound with:              speaker-test -t sine -f 440 -l 1"
