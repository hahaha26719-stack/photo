#!/bin/bash
# Removes the captive portal and restores wlan0 / WiFi autoconnect. eth0 is never touched.
[ "$EUID" = 0 ] || { echo "run as root"; exit 1; }
systemctl disable --now captive-portal portal-firewall portal-ap 2>/dev/null
rm -f /etc/systemd/system/captive-portal.service /etc/systemd/system/portal-firewall.service /etc/systemd/system/portal-ap.service /etc/hostapd/portal.conf
systemctl daemon-reload
LAN=wlan0; [ -f /etc/captive-portal.env ] && . /etc/captive-portal.env
for spec in "filter INPUT -i $LAN -j PORTAL_IN" "filter FORWARD -j PORTAL_FWD" \
            "nat PREROUTING -i $LAN -j PORTAL_PRE" "nat POSTROUTING -j PORTAL_POST"; do
  set -- $spec; t=$1; c=$2; shift 2
  while iptables -t $t -D $c "$@" 2>/dev/null; do :; done
done
for c in PORTAL_IN PORTAL_FWD PORTAL_USERS $(iptables -S | awk '/^-N pu_/{print $2}'); do
  iptables -F $c 2>/dev/null; done
for c in PORTAL_IN PORTAL_FWD PORTAL_USERS $(iptables -S | awk '/^-N pu_/{print $2}'); do
  iptables -X $c 2>/dev/null; done
iptables -t nat -F PORTAL_PRE 2>/dev/null; iptables -t nat -X PORTAL_PRE 2>/dev/null
iptables -t nat -F PORTAL_POST 2>/dev/null; iptables -t nat -X PORTAL_POST 2>/dev/null
ipset destroy authed 2>/dev/null; ipset destroy dnsseen 2>/dev/null
rm -f /etc/dnsmasq.d/portal.conf /etc/sysctl.d/90-captive-portal.conf
sed -i '/^DNSMASQ_EXCEPT="lo"$/d' /etc/default/dnsmasq 2>/dev/null
systemctl disable --now dnsmasq 2>/dev/null
sysctl -qw net.ipv4.ip_forward=0
nmcli con delete portal-ap 2>/dev/null
ip addr flush dev "$LAN" 2>/dev/null
rm -f /etc/NetworkManager/conf.d/99-captive-portal.conf
nmcli general reload conf 2>/dev/null; nmcli dev set "$LAN" managed yes 2>/dev/null
if [ -f /etc/captive-portal.wifi-autoconnect ]; then
  while read -r c; do [ -n "$c" ] && nmcli con mod "$c" connection.autoconnect yes; done \
    < /etc/captive-portal.wifi-autoconnect
  rm -f /etc/captive-portal.wifi-autoconnect
fi
rm -f /etc/captive-portal.env
echo "Removed. User database kept in /var/lib/captive-portal (delete it if unwanted)."
