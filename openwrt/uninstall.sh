#!/bin/sh
# Removes the captive portal from OpenWrt. WiFi networks that setup disabled are turned back on.
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
/etc/init.d/captive-portal stop 2>/dev/null; /etc/init.d/captive-portal disable 2>/dev/null
rm -f /etc/init.d/captive-portal
LAN=br-guest
for spec in "filter INPUT -i $LAN -j PORTAL_IN" "filter FORWARD -j PORTAL_FWD" \
            "nat PREROUTING -i $LAN -j PORTAL_PRE" "nat POSTROUTING -j PORTAL_POST"; do
  set -- $spec; t=$1; c=$2; shift 2
  while iptables -t $t -D $c "$@" 2>/dev/null; do :; done
done
for c in PORTAL_IN PORTAL_FWD PORTAL_USERS $(iptables -S | awk '/^-N pu_/{print $2}'); do iptables -F $c 2>/dev/null; done
for c in PORTAL_IN PORTAL_FWD PORTAL_USERS $(iptables -S | awk '/^-N pu_/{print $2}'); do iptables -X $c 2>/dev/null; done
for c in PORTAL_PRE PORTAL_POST; do iptables -t nat -F $c 2>/dev/null; iptables -t nat -X $c 2>/dev/null; done
ipset destroy authed 2>/dev/null; ipset destroy dnsseen 2>/dev/null
for i in $(uci show wireless | sed -n 's/^wireless\.\(portal_[^.=]*\)=wifi-iface$/\1/p'); do uci delete wireless.$i; done
for i in $(uci show wireless | sed -n 's/^wireless\.\([^.=]*\)=wifi-iface$/\1/p'); do uci set wireless.$i.disabled=0; done
for s in guest fwd_guest_wan guest_dhcp guest_dns guest_portal; do uci -q delete firewall.$s; done
uci -q delete dhcp.guest; uci -q delete network.guest; uci -q delete network.guest_dev
uci commit
/etc/init.d/network reload; wifi reload; /etc/init.d/firewall restart; /etc/init.d/dnsmasq restart
rm -f /etc/captive-portal.env
sed -i '\#^/etc/captive-portal#d' /etc/sysupgrade.conf
echo "Removed. User database kept in /etc/captive-portal/ (delete it if unwanted)."
echo "Note: the re-enabled WiFi may be open; set a password in LuCI (Network > Wireless)."
