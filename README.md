# Captive portal for Banana Pi BPI-P2 Zero

Layout: internet WiFi -> Pi `wlan0` (uplink) -> Pi onboard ethernet port `eth0` -> Netgear (AP mode) -> guests.

## Install
1. Netgear: disable DHCP/router mode (set to Access Point mode), plug one of its LAN ports into the Pi's Ethernet port.
2. Pi: join your internet WiFi (`nmtui`).
3. `sudo ./setup.sh` (asks for the admin password).
4. From a phone on the Netgear WiFi, open `http://192.168.50.1:8080/admin`, create users.

## Behavior
- Unsigned devices: only DNS and the sign-in page work. Phones show the sign-in popup.
- Signed in: internet, minus that user's blocked sites (matched in the HTTPS SNI / HTTP Host).
- Blocked times (`HH:MM-HH:MM`, may cross midnight): login refused, active sessions dropped within 30s.
- Sessions also end after 12h or when the device leaves the network.
- Blocked for everyone: DNS-over-TLS, QUIC, public DoH resolvers, OpenVPN/WireGuard/IPsec/L2TP/PPTP. Disguised VPNs on port 443 still get through.
- Plain DNS is forced to the Pi.

## Limits
- The uplink is the Pi's onboard 2.4 GHz WiFi and the LAN port is 10/100, so expect roughly 20-50 Mbps. If the interface names differ (check `ip link`), run `LAN=<name> WAN=<name> sudo -E ./setup.sh`.
- Blocking uses `iptables -m string`; `setup.sh` checks the kernel supports it.
- The admin page is plain HTTP on the LAN; use a strong password.
