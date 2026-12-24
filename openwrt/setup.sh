#!/bin/sh
# Captive portal on OpenWrt (tested target: Netgear R6700 v2, OpenWrt 24.10 / 25.12).
# One open WiFi (2.4 + 5 GHz) on its own network 192.168.50.0/24 with the sign-in page.
# Wired LAN ports stay a normal trusted network (192.168.1.0/24, admin panel, Pi, PCs).
set -e
[ "$(id -u)" = 0 ] || { echo "run as root"; exit 1; }
DIR=$(cd "$(dirname "$0")" && pwd)
PI_IP=192.168.50.1; NET=192.168.50.0/24; LAN=br-guest
WAN=$(uci -q get network.wan.device || echo wan)

printf "WiFi name (SSID) [School WiFi]: "; read -r SSID; SSID=${SSID:-School WiFi}
printf "WiFi country code (US, GB, IL, DE...) [US]: "; read -r CC; CC=${CC:-US}
case "$CC" in [A-Z][A-Z]) ;; *) echo "country code must be 2 capital letters"; exit 1;; esac
[ ${#SSID} -le 32 ] || { echo "SSID max 32 characters"; exit 1; }
if [ -z "$ADMIN_PASSWORD" ]; then
  printf "Choose an admin panel password: "
  stty -echo 2>/dev/null || true; read -r ADMIN_PASSWORD; stty echo 2>/dev/null || true; echo
fi
[ -n "$ADMIN_PASSWORD" ] || { echo "admin password required"; exit 1; }

echo "== Installing packages (needs internet on the WAN port) =="
if command -v apk >/dev/null; then
  PM_UPDATE="apk update"; PM_ADD="apk add"
else
  PM_UPDATE="opkg update"; PM_ADD="opkg install"
fi
$PM_UPDATE
$PM_ADD python3 python3-sqlite3 iptables-nft ipset kmod-ipt-ipset kmod-nft-compat \
        iptables-mod-filter kmod-ipt-filter iptables-mod-conntrack-extra kmod-ipt-conntrack-extra
$PM_ADD iptables-mod-ipset 2>/dev/null || true   # SET target, if packaged separately
$PM_ADD python3-flask 2>/dev/null || { $PM_ADD python3-pip && pip3 install flask; }
python3 -c "import flask, sqlite3" || { echo "ERROR: python flask/sqlite3 missing"; exit 1; }
iptables -j SET --help >/dev/null 2>&1 || { echo "ERROR: iptables SET target missing"; exit 1; }
for m in string connbytes connmark multiport set; do
  iptables -m $m --help >/dev/null 2>&1 || { echo "ERROR: iptables $m match missing"; exit 1; }
done

echo "== Installing portal =="
mkdir -p /opt/captive-portal /var/lib/captive-portal /etc/captive-portal
cp "$DIR/app.py" "$DIR/fw.py" "$DIR/rules.sh" "$DIR/run.sh" /opt/captive-portal/
cp "$DIR/captive-portal.init" /etc/init.d/captive-portal
cp "$DIR/uninstall.sh" /opt/captive-portal/uninstall.sh
chmod +x /etc/init.d/captive-portal /opt/captive-portal/*.sh
# keep the DB on flash (survives reboot); /var is RAM on OpenWrt
DB=/etc/captive-portal/portal.db
q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
umask 077
cat > /etc/captive-portal.env <<ENV
ADMIN_PASSWORD=$(q "$ADMIN_PASSWORD")
SECRET_KEY=$(python3 -c 'import secrets;print(secrets.token_hex(32))')
PI_IP=$PI_IP
NET=$NET
LAN=$LAN
WAN=$WAN
DB_PATH=$DB
ENV
umask 022
grep -qx /etc/captive-portal.env /etc/sysupgrade.conf 2>/dev/null || {
  echo /etc/captive-portal.env >> /etc/sysupgrade.conf
  echo /etc/captive-portal/ >> /etc/sysupgrade.conf
}

echo "== Guest network =="
uci -q delete network.guest_dev || true
uci set network.guest_dev=device
uci set network.guest_dev.type=bridge
uci set network.guest_dev.name=$LAN
uci set network.guest_dev.bridge_empty=1
uci -q delete network.guest || true
uci set network.guest=interface
uci set network.guest.proto=static
uci set network.guest.device=$LAN
uci set network.guest.ipaddr=$PI_IP
uci set network.guest.netmask=255.255.255.0

uci -q delete dhcp.guest || true
uci set dhcp.guest=dhcp
uci set dhcp.guest.interface=guest
uci set dhcp.guest.start=20
uci set dhcp.guest.limit=230
uci set dhcp.guest.leasetime=12h
uci set dhcp.guest.ra=disabled       # IPv4 only: the filter rules are IPv4
uci set dhcp.guest.dhcpv6=disabled

for s in guest fwd_guest_wan guest_dhcp guest_dns guest_portal; do uci -q delete firewall.$s || true; done
uci set firewall.guest=zone
uci set firewall.guest.name=guest
uci add_list firewall.guest.network=guest
uci set firewall.guest.input=REJECT
uci set firewall.guest.output=ACCEPT
uci set firewall.guest.forward=REJECT
uci set firewall.fwd_guest_wan=forwarding
uci set firewall.fwd_guest_wan.src=guest
uci set firewall.fwd_guest_wan.dest=wan
uci set firewall.fwd_guest_wan.family=ipv4
rule() { uci set firewall.$1=rule; uci set firewall.$1.name="$2"; uci set firewall.$1.src=guest
         uci set firewall.$1.proto="$3"; uci set firewall.$1.dest_port="$4"; uci set firewall.$1.target=ACCEPT; }
rule guest_dhcp Guest-DHCP udp 67-68
rule guest_dns Guest-DNS "tcp udp" 53
rule guest_portal Guest-Portal tcp 8080

echo "== WiFi (one open network on every radio) =="
for r in $(uci show wireless | sed -n 's/^wireless\.\([^.=]*\)=wifi-device$/\1/p'); do
  uci set wireless.$r.disabled=0
  uci set wireless.$r.country="$CC"
  # turn off every other network on this radio so there is only one WiFi
  for i in $(uci show wireless | sed -n 's/^wireless\.\([^.=]*\)=wifi-iface$/\1/p'); do
    [ "$(uci -q get wireless.$i.device)" = "$r" ] && [ "$i" != "portal_$r" ] && uci set wireless.$i.disabled=1
  done
  uci -q delete wireless.portal_$r || true
  uci set wireless.portal_$r=wifi-iface
  uci set wireless.portal_$r.device=$r
  uci set wireless.portal_$r.mode=ap
  uci set wireless.portal_$r.ssid="$SSID"
  uci set wireless.portal_$r.encryption=none
  uci set wireless.portal_$r.network=guest
  uci set wireless.portal_$r.disabled=0
done

uci commit
/etc/init.d/network reload
sleep 5
wifi reload
/etc/init.d/firewall restart
/etc/init.d/dnsmasq restart
/etc/init.d/captive-portal enable
/etc/init.d/captive-portal restart
sleep 5
if pgrep -f /opt/captive-portal/app.py >/dev/null; then
  echo
  echo "Done. WiFi: \"$SSID\" (open, sign-in page on connect)"
  echo "Admin panel: http://192.168.1.1:8080/admin  (from a wired PC, or http://$PI_IP:8080/admin on WiFi)"
else
  echo "ERROR: portal not running. See: logread -e python | tail -30"; exit 1
fi
