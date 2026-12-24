#!/bin/bash
# Run as root on the Banana Pi P2 Zero (Armbian bookworm).
# eth0 (internet, 192.168.1.47) is NOT touched. wlan0 becomes an open guest WiFi hotspot.
# Existing iptables rules (Tailscale) and services (nginx, fleetpanel, ssh) are kept.
set -e
[ "$EUID" = 0 ] || { echo "run as root"; exit 1; }
LAN=${LAN:-wlan0}; WAN=${WAN:-eth0}; PI_IP=192.168.50.1; NET=192.168.50.0/24
DIR=$(cd "$(dirname "$0")" && pwd)

# re-running: stop our own services so the port check below doesn't trip on them
systemctl stop captive-portal portal-ap dnsmasq 2>/dev/null || true

for p in 8080 53 67; do
  if ss -Hltun "sport = :$p" | grep -q .; then echo "ERROR: port $p already in use"; exit 1; fi
done

BACKUP=/root/captive-portal-backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BACKUP"
iptables-save > "$BACKUP/iptables.rules"
echo "Firewall backup: $BACKUP/iptables.rules"

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y python3-flask ipset dnsmasq hostapd iw
systemctl disable --now hostapd 2>/dev/null || true   # we run our own unit
iptables -j SET --help >/dev/null 2>&1 || { echo "ERROR: iptables SET target missing"; exit 1; }
for m in string connbytes connmark multiport; do
  iptables -m $m --help >/dev/null 2>&1 || { echo "ERROR: kernel lacks iptables $m match"; exit 1; }
done

read -rp  "Guest WiFi name (SSID) [Guest WiFi]: " SSID; SSID=${SSID:-Guest WiFi}
read -rp  "WiFi country code (US, GB, IL, DE...) [US]: " CC; CC=${CC:-US}
read -rp  "WiFi channel 1, 6 or 11 [6]: " CH; CH=${CH:-6}
case "$CH" in 1|6|11) ;; *) echo "channel must be 1, 6 or 11"; exit 1;; esac
[[ "$CC" =~ ^[A-Z]{2}$ ]] || { echo "country code must be 2 capital letters"; exit 1; }
[ ${#SSID} -le 32 ] || { echo "SSID max 32 characters"; exit 1; }
read -rsp "Choose an admin panel password: " ADMINPW; echo
[ -n "$ADMINPW" ] || { echo "admin password required"; exit 1; }

mkdir -p /opt/captive-portal /var/lib/captive-portal
cp "$DIR"/app.py "$DIR"/fw.py "$DIR"/rules.sh "$DIR"/uninstall.sh /opt/captive-portal/
chmod +x /opt/captive-portal/*.sh
( umask 077; cat > /etc/captive-portal.env <<ENV
ADMIN_PASSWORD=$ADMINPW
SECRET_KEY=$(python3 -c 'import secrets;print(secrets.token_hex(32))')
PI_IP=$PI_IP
NET=$NET
LAN=$LAN
WAN=$WAN
ENV
)

# wlan0 can't be a hotspot and a WiFi client at once: stop saved WiFi networks auto-connecting
nmcli -t -f NAME,TYPE con show | awk -F: '$2=="802-11-wireless" && $1!="portal-ap"{print $1}' \
  > /etc/captive-portal.wifi-autoconnect
while read -r c; do [ -n "$c" ] && nmcli con mod "$c" connection.autoconnect no; done \
  < /etc/captive-portal.wifi-autoconnect

# hotspot via hostapd (NetworkManager's built-in hotspot doesn't broadcast on this chip)
nmcli con delete portal-ap 2>/dev/null || true
nmcli radio wifi on
cat > /etc/NetworkManager/conf.d/99-captive-portal.conf <<CONF
[keyfile]
unmanaged-devices=interface-name:$LAN
CONF
nmcli general reload conf || systemctl reload NetworkManager
nmcli dev set "$LAN" managed no || true
mkdir -p /etc/hostapd
cat > /etc/hostapd/portal.conf <<CONF
interface=$LAN
driver=nl80211
ssid=$SSID
hw_mode=g
channel=$CH
country_code=$CC
ieee80211d=1
ieee80211n=1
wmm_enabled=1
CONF
cat > /etc/systemd/system/portal-ap.service <<UNIT
[Unit]
Description=Captive portal guest WiFi (hostapd)
After=NetworkManager.service
Before=dnsmasq.service captive-portal.service
[Service]
ExecStartPre=-/usr/sbin/iw dev $LAN set power_save off
ExecStartPre=/usr/sbin/ip link set $LAN up
ExecStartPre=-/usr/sbin/ip addr add $PI_IP/24 dev $LAN
ExecStart=/usr/sbin/hostapd /etc/hostapd/portal.conf
Restart=on-failure
RestartSec=5
[Install]
WantedBy=multi-user.target
UNIT

grep -qx 'DNSMASQ_EXCEPT="lo"' /etc/default/dnsmasq 2>/dev/null || \
  echo 'DNSMASQ_EXCEPT="lo"' >> /etc/default/dnsmasq   # don't take over the Pi's own DNS
cat > /etc/dnsmasq.d/portal.conf <<CONF
interface=$LAN
bind-dynamic
no-resolv
server=9.9.9.9
server=1.1.1.1
dhcp-range=192.168.50.20,192.168.50.250,12h
dhcp-option=3,$PI_IP
dhcp-option=6,$PI_IP
CONF
echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/90-captive-portal.conf

cat > /etc/systemd/system/portal-firewall.service <<UNIT
[Unit]
Description=Captive portal firewall rules
After=network-online.target tailscaled.service
Wants=network-online.target
[Service]
Type=oneshot
RemainAfterExit=yes
EnvironmentFile=/etc/captive-portal.env
ExecStart=/opt/captive-portal/rules.sh
[Install]
WantedBy=multi-user.target
UNIT
cat > /etc/systemd/system/captive-portal.service <<UNIT
[Unit]
Description=Captive portal web app
After=portal-firewall.service
Requires=portal-firewall.service
[Service]
EnvironmentFile=/etc/captive-portal.env
WorkingDirectory=/opt/captive-portal
ExecStart=/usr/bin/python3 /opt/captive-portal/app.py
Restart=always
[Install]
WantedBy=multi-user.target
UNIT
systemctl daemon-reload
systemctl enable --now portal-ap
sleep 3
systemctl is-active --quiet portal-ap || { echo "ERROR: hotspot failed: journalctl -u portal-ap -n 30"; exit 1; }
systemctl enable --now portal-firewall
systemctl enable captive-portal; systemctl restart captive-portal
systemctl enable dnsmasq; systemctl restart dnsmasq
echo
echo "Done. Guest WiFi: \"$SSID\" (open, sign-in page appears on connect)"
echo "Admin panel: http://192.168.1.47:8080/admin   (from home network)"
echo "Undo everything: sudo /opt/captive-portal/uninstall.sh"
