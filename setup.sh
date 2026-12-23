#!/bin/bash
# Run as root on the Banana Pi P2 Zero (Armbian bookworm).
# eth0 (internet, 192.168.1.47) is NOT touched. wlan0 becomes an open guest WiFi hotspot.
# Existing iptables rules (Tailscale) and services (nginx, fleetpanel, ssh) are kept.
set -e
[ "$EUID" = 0 ] || { echo "run as root"; exit 1; }
LAN=${LAN:-wlan0}; WAN=${WAN:-eth0}; PI_IP=192.168.50.1; NET=192.168.50.0/24
DIR=$(cd "$(dirname "$0")" && pwd)

for p in 8080 53 67; do
  if ss -Hltun "sport = :$p" | grep -q .; then echo "ERROR: port $p already in use"; exit 1; fi
done

BACKUP=/root/captive-portal-backup-$(date +%Y%m%d-%H%M%S)
mkdir -p "$BACKUP"
iptables-save > "$BACKUP/iptables.rules"
echo "Firewall backup: $BACKUP/iptables.rules"

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y python3-flask ipset dnsmasq
iptables -m string --help >/dev/null 2>&1 || { echo "ERROR: kernel lacks iptables string match"; exit 1; }

read -rp  "Guest WiFi name (SSID) [Guest WiFi]: " SSID; SSID=${SSID:-Guest WiFi}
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

nmcli radio wifi on
nmcli con delete portal-ap 2>/dev/null || true
nmcli con add type wifi ifname "$LAN" con-name portal-ap ssid "$SSID" \
  802-11-wireless.mode ap 802-11-wireless.band bg 802-11-wireless.channel 6 \
  ipv4.method manual ipv4.addresses $PI_IP/24 ipv6.method disabled connection.autoconnect yes
nmcli con up portal-ap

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
systemctl enable --now portal-firewall captive-portal
systemctl enable dnsmasq; systemctl restart dnsmasq
echo
echo "Done. Guest WiFi: \"$SSID\" (open, sign-in page appears on connect)"
echo "Admin panel: http://192.168.1.47:8080/admin   (from home network)"
echo "Undo everything: sudo /opt/captive-portal/uninstall.sh"
