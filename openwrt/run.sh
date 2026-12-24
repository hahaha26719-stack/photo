#!/bin/sh
# Started by procd (/etc/init.d/captive-portal). Loads config, applies firewall, runs the app.
set -a; . /etc/captive-portal.env; set +a
# musl needs TZ in the environment for local time (blocked times); OpenWrt keeps it in /etc/TZ
[ -s /etc/TZ ] && export TZ="$(cat /etc/TZ)"
sh /opt/captive-portal/rules.sh
exec python3 /opt/captive-portal/app.py
