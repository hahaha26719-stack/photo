#!/bin/bash
# Base firewall. LAN = USB ethernet to the Netgear (AP mode), WAN = onboard wifi.
LAN=${LAN:-eth0}; WAN=${WAN:-wlan0}; PI_IP=${PI_IP:-192.168.50.1}
set -e
sysctl -qw net.ipv4.ip_forward=1
ipset create authed hash:ip -exist
iptables -F; iptables -t nat -F
iptables -X USERS 2>/dev/null || true
iptables -N USERS

iptables -P INPUT DROP; iptables -P FORWARD DROP; iptables -P OUTPUT ACCEPT
# --- INPUT: Pi services for the LAN only ---
iptables -A INPUT -i lo -j ACCEPT
iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A INPUT -i $WAN -p tcp --dport 22 -j ACCEPT   # ssh from the uplink side (remove if unwanted)
iptables -A INPUT -i $LAN -p udp --dport 67 -j ACCEPT
iptables -A INPUT -i $LAN -p udp --dport 53 -j ACCEPT
iptables -A INPUT -i $LAN -p tcp --dport 53 -j ACCEPT
iptables -A INPUT -i $LAN -p tcp --dport 8080 -j ACCEPT
iptables -A INPUT -i $LAN -p icmp -j ACCEPT

# --- NAT ---
iptables -t nat -A POSTROUTING -o $WAN -j MASQUERADE
# force all DNS through the Pi
for p in udp tcp; do
  iptables -t nat -A PREROUTING -i $LAN ! -d $PI_IP -p $p --dport 53 -j DNAT --to $PI_IP
done
# unauthenticated HTTP -> portal (triggers the sign-in popup on phones)
iptables -t nat -A PREROUTING -i $LAN -p tcp --dport 80 ! -d $PI_IP \
  -m set ! --match-set authed src -j DNAT --to $PI_IP:8080

# --- FORWARD ---
iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
# DNS-over-TLS, QUIC, VPNs, public DoH resolvers
iptables -A FORWARD -i $LAN -p tcp --dport 853 -j REJECT
iptables -A FORWARD -i $LAN -p udp --dport 853 -j REJECT
iptables -A FORWARD -i $LAN -p udp --dport 443 -j REJECT
for port in 1194 51820 500 4500 1701; do iptables -A FORWARD -i $LAN -p udp --dport $port -j REJECT; done
for port in 1194 1723; do iptables -A FORWARD -i $LAN -p tcp --dport $port -j REJECT; done
iptables -A FORWARD -i $LAN -p gre -j DROP
iptables -A FORWARD -i $LAN -p esp -j DROP
iptables -A FORWARD -i $LAN -p tcp --dport 443 \
  -d 1.1.1.1,1.0.0.1,8.8.8.8,8.8.4.4,9.9.9.9,149.112.112.112,208.67.222.222,208.67.220.220 -j REJECT
# per-user blocked sites, then allow signed-in devices
iptables -A FORWARD -i $LAN -j USERS
iptables -A FORWARD -i $LAN -o $WAN -m set --match-set authed src -j ACCEPT
