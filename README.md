# Captive portal for Banana Pi BPI-P2 Zero

Layout: home router -> Pi `eth0` (192.168.1.47, unchanged) -> Pi onboard WiFi `wlan0` = open guest hotspot.

## Install
```
git clone --single-branch --depth 1 -b captive-portal https://github.com/hahaha26719-stack/photo.git captive-portal
cd captive-portal && sudo ./setup.sh
```
It asks for the guest WiFi name, country code, channel and an admin password, then:
- backs up your firewall rules to `/root/captive-portal-backup-*/`
- turns `wlan0` into a hostapd hotspot on `192.168.50.1` (NetworkManager stops managing wlan0; saved WiFi networks stop auto-connecting)
- adds its own firewall chains only; Tailscale, nginx, fleetpanel and SSH on eth0 keep working

Admin panel: `http://192.168.1.47:8080/admin` from the home network (or `http://192.168.50.1:8080/admin` from the guest WiFi).

Undo: `sudo /opt/captive-portal/uninstall.sh`

## Behavior
- Not signed in: only the sign-in page. Phones show the sign-in popup.
- Signed in: internet only. Guests can't reach the home network, Tailscale, or the Pi's other services.
- Sites per user, two modes (matched on the site name in HTTPS/HTTP, so `wikipedia.org` also covers `en.wikipedia.org`):
  - **Allow only these sites** (default for new users): every other website and all non-web traffic is blocked. Most sites also load files from other domains (e.g. YouTube needs `youtube.com`, `googlevideo.com`, `ytimg.com`, `ggpht.com`); add those too, or the page breaks.
  - **Block these sites**: everything else works.
- Blocked times per user (`HH:MM-HH:MM`, may cross midnight): login refused, active sessions cut within 30s.
- Sessions end after 12h or when the device leaves.
- Blocked for everyone: DNS-over-TLS, QUIC, public DoH, OpenVPN/WireGuard/Tailscale/IPsec/L2TP/PPTP. Disguised VPNs on port 443 still get through.

## Limits
- Onboard 2.4 GHz WiFi: short range, roughly 10 devices. For more range use a USB WiFi adapter with an antenna (`LAN=wlan1 sudo -E ./setup.sh`) or a USB Ethernet adapter to the Netgear.
- Hotspot problems: `journalctl -u portal-ap -n 30`
- Admin page is plain HTTP; use a strong password.
