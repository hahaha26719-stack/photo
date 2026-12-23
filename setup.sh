#!/bin/bash
# Run as root on the Banana Pi M2 Zero (Armbian/Debian).
# Prereq: wlan0 already connected to your internet WiFi (nmtui); eth0 is the onboard Ethernet port, cabled to the Netgear.
set -e
[ "$EUID" = 0 ] || { echo "run as root"; exit 1; }
LAN=${LAN:-eth0}; WAN=${WAN:-wlan0}; PI_IP=192.168.50.1
DIR=$(cd "$(dirname "$0")" && pwd)

apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y python3-flask iptables ipset dnsmasq network-manager
modprobe xt_string || true
iptables -m string --help >/dev/null 2>&1 || { echo "ERROR: kernel lacks iptables string match (xt_string)"; exit 1; }

read -rsp "Choose an admin panel password: " ADMINPW; echo
mkdir -p /opt/captive-portal /var/lib/captive-portal
cp "$DIR"/app.py "$DIR"/fw.py "$DIR"/rules.sh /opt/captive-portal/
chmod +x /opt/captive-portal/rules.sh
umask 077
cat > /etc/captive-portal.env <<ENV
ADMIN_PASSWORD=$ADMINPW
SECRET_KEY=$(python3 -c 'import secrets;print(secrets.token_hex(32))')
PI_IP=$PI_IP
LAN=$LAN
WAN=$WAN
ENV
umask 022

nmcli con delete lan 2>/dev/null || true
nmcli con add type ethernet ifname "$LAN" con-name lan ipv4.method manual \
  ipv4.addresses $PI_IP/24 ipv6.method disabled
nmcli con up lan || true

cat > /etc/dnsmasq.d/portal.conf <<CONF
interface=$LAN
bind-interfaces
no-resolv
server=9.9.9.9
server=1.1.1.1
dhcp-range=192.168.50.20,192.168.50.250,12h
dhcp-option=3,$PI_IP
dhcp-option=6,$PI_IP
CONF

cat > /etc/systemd/system/portal-firewall.service <<UNIT
[Unit]
Description=Captive portal base firewall
After=network-online.target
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
echo "Done. Admin panel: http://$PI_IP:8080/admin (from a device on the Netgear WiFi)"
