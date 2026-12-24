#!/bin/sh
# One-line bootstrap on the router:
#   wget -O- https://raw.githubusercontent.com/hahaha26719-stack/photo/captive-portal/openwrt/install.sh | sh
set -e
BASE=https://raw.githubusercontent.com/hahaha26719-stack/photo/captive-portal
D=/tmp/captive-portal; rm -rf $D; mkdir -p $D; cd $D
for f in app.py fw.py rules.sh openwrt/setup.sh openwrt/run.sh openwrt/captive-portal.init openwrt/uninstall.sh; do
  wget -q "$BASE/$f" -O "$(basename $f)"
done
echo "Downloaded to $D. Now run:  sh $D/setup.sh"
