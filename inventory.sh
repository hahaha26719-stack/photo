#!/bin/bash
# Read-only: prints what is running on this Pi. Changes nothing.
# Usage: sudo ./inventory.sh > inventory.txt   (then paste the file contents to Kiro)
echo "== OS =="; cat /etc/os-release | head -4; uname -r
echo "== Interfaces =="; ip -br addr; ip route
echo "== NetworkManager connections =="; nmcli -t -f NAME,TYPE,DEVICE con show 2>/dev/null
echo "== Listening ports =="; ss -tulpn
echo "== Running services =="; systemctl list-units --type=service --state=running --no-legend | awk '{print $1}'
echo "== Docker =="; docker ps --format '{{.Names}}\t{{.Ports}}' 2>/dev/null || echo "no docker"
echo "== iptables =="; iptables -S 2>/dev/null; iptables -t nat -S 2>/dev/null
echo "== nftables =="; nft list ruleset 2>/dev/null | head -50
echo "== DNS/DHCP =="; systemctl is-active dnsmasq systemd-resolved isc-dhcp-server pihole-FTL 2>/dev/null
echo "== ip_forward =="; sysctl net.ipv4.ip_forward
echo "== xt_string support =="; modprobe xt_string 2>&1; iptables -m string --help >/dev/null 2>&1 && echo yes || echo no
echo "== Memory/disk =="; free -m; df -h /
