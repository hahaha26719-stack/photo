#!/bin/sh
# Portal firewall. Only adds its own PORTAL_* chains and only touches guest traffic.
# Existing rules (Tailscale, nginx, fleetpanel, ssh on eth0) are left alone.
# LAN = guest WiFi hotspot, WAN = internet uplink.
LAN=${LAN:-wlan0}; WAN=${WAN:-eth0}; PI_IP=${PI_IP:-192.168.50.1}; NET=${NET:-192.168.50.0/24}
# A signed-in device must keep using the portal DNS. If it sends no DNS request for
# DNS_GRACE seconds (e.g. it switched to DNS-over-HTTPS or a VPN), its internet is cut
# until it asks the portal DNS again.
DNS_GRACE=${DNS_GRACE:-300}
set -e
sysctl -qw net.ipv4.ip_forward=1
sysctl -qw net.netfilter.nf_conntrack_acct=1   # needed for allowlist (connbytes)
ipset create authed hash:ip -exist

chain() { iptables -t "$1" -N "$2" 2>/dev/null || iptables -t "$1" -F "$2"; }
hook() { # hook <table> <builtin> <args...>: put our jump at the top, exactly once
  local t=$1 c=$2; shift 2
  while iptables -t "$t" -D "$c" "$@" 2>/dev/null; do :; done
  iptables -t "$t" -I "$c" 1 "$@"
}
chain filter PORTAL_IN; chain filter PORTAL_FWD; chain filter PORTAL_USERS
chain nat PORTAL_PRE; chain nat PORTAL_POST
# (re)create after flushing, so a changed DNS_GRACE takes effect
if ! ipset create dnsseen hash:ip timeout "$DNS_GRACE" -exist 2>/dev/null; then
  ipset destroy dnsseen; ipset create dnsseen hash:ip timeout "$DNS_GRACE"
fi

# --- Guests -> the Pi itself: only DHCP, DNS, portal ---
iptables -A PORTAL_IN -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A PORTAL_IN -p udp --dport 67 -j ACCEPT
# every DNS request (re)starts the device's DNS_GRACE timer
iptables -A PORTAL_IN -p udp --dport 53 -j SET --add-set dnsseen src --exist
iptables -A PORTAL_IN -p tcp --dport 53 -j SET --add-set dnsseen src --exist
iptables -A PORTAL_IN -p udp --dport 53 -j ACCEPT
iptables -A PORTAL_IN -p tcp --dport 53 -j ACCEPT
iptables -A PORTAL_IN -p tcp --dport 8080 -j ACCEPT
iptables -A PORTAL_IN -p icmp -j ACCEPT
iptables -A PORTAL_IN -j DROP

# --- Forwarding ---
# replies to guests; nothing else may enter the guest network
iptables -A PORTAL_FWD -o $LAN -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A PORTAL_FWD -o $LAN -j DROP
# guests only go out to the internet: no home LAN, no Tailscale, no private ranges
iptables -A PORTAL_FWD -i $LAN ! -o $WAN -j DROP
iptables -A PORTAL_FWD -i $LAN -d 10.0.0.0/8,172.16.0.0/12,192.168.0.0/16,100.64.0.0/10,169.254.0.0/16 -j DROP
# DNS-over-TLS, QUIC, VPNs, public DoH resolvers
iptables -A PORTAL_FWD -i $LAN -p tcp --dport 853 -j REJECT
iptables -A PORTAL_FWD -i $LAN -p udp --dport 853 -j REJECT
iptables -A PORTAL_FWD -i $LAN -p udp --dport 443 -j REJECT
for p in 1194 51820 41641 500 4500 1701; do iptables -A PORTAL_FWD -i $LAN -p udp --dport $p -j REJECT; done
for p in 1194 1723; do iptables -A PORTAL_FWD -i $LAN -p tcp --dport $p -j REJECT; done
iptables -A PORTAL_FWD -i $LAN -p gre -j DROP
iptables -A PORTAL_FWD -i $LAN -p esp -j DROP
iptables -A PORTAL_FWD -i $LAN -p tcp --dport 443 \
  -d 1.1.1.1,1.0.0.1,8.8.8.8,8.8.4.4,9.9.9.9,149.112.112.112,208.67.222.222,208.67.220.220 -j REJECT
# no DNS request to the portal recently -> no internet until there is one
iptables -A PORTAL_FWD -i $LAN -m set ! --match-set dnsseen src -j REJECT
# per-user blocked sites (checked on every packet, so the HTTPS site name is seen)
iptables -A PORTAL_FWD -i $LAN -j PORTAL_USERS
iptables -A PORTAL_FWD -i $LAN -m set --match-set authed src -j ACCEPT
iptables -A PORTAL_FWD -i $LAN -j DROP

# --- NAT ---
for p in udp tcp; do
  iptables -t nat -A PORTAL_PRE ! -d $PI_IP -p $p --dport 53 -j DNAT --to $PI_IP
done
iptables -t nat -A PORTAL_PRE -p tcp --dport 80 ! -d $PI_IP \
  -m set ! --match-set authed src -j DNAT --to $PI_IP:8080
iptables -t nat -A PORTAL_POST -s $NET -o $WAN -j MASQUERADE

hook filter INPUT -i $LAN -j PORTAL_IN
hook filter FORWARD -j PORTAL_FWD
hook nat PREROUTING -i $LAN -j PORTAL_PRE
hook nat POSTROUTING -j PORTAL_POST
