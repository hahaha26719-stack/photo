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
- DNS check: a signed-in device must keep sending DNS requests to the portal. If none arrive for 5 minutes
  (device switched to its own DNS, DNS-over-HTTPS or a VPN), its internet is cut until it asks the portal
  DNS again. The admin panel shows "DNS ok" / "no DNS: internet cut" per device. Change the time with
  `DNS_GRACE=<seconds>` in `/etc/captive-portal.env`.
- Blocked for everyone: DNS-over-TLS, QUIC, public DoH, OpenVPN/WireGuard/Tailscale/IPsec/L2TP/PPTP. Disguised VPNs on port 443 still get through.

## Limits
- Onboard 2.4 GHz WiFi: short range, roughly 10 devices. For more range use a USB WiFi adapter with an antenna (`LAN=wlan1 sudo -E ./setup.sh`) or a USB Ethernet adapter to the Netgear.
- Hotspot problems: `journalctl -u portal-ap -n 30`
- Admin page is plain HTTP; use a strong password.

---

# Router version (Netgear R6700 v2 with OpenWrt)

Runs everything on the router; the Pi is not needed. One open WiFi (2.4 + 5 GHz) where everyone
signs in. Wired LAN ports stay a normal trusted network (`192.168.1.0/24`).

## Before you start
- Write down any router settings you need (WiFi name/password, port forwards). Flashing wipes them.
- Download and keep the stock Netgear R6700v2 firmware (netgear.com support) to switch back.
- Have a phone with mobile data. The whole house is offline during the switch.

## 1. Flash OpenWrt
1. Download the R6700 v2 **factory** image from the OpenWrt firmware selector
   (https://firmware-selector.openwrt.org, search "R6700 v2"). It ends in `-squashfs-factory.img`.
2. On a wired PC: Netgear admin page > ADVANCED > Administration > Router Update > Browse >
   select the file > Upload. It warns the version looks older: confirm. Don't unplug for ~5 minutes.
3. If the Netgear page rejects the file, nothing changed. Use `nmrpflash` with the same file instead.
4. Browse to `http://192.168.1.1` (OpenWrt LuCI). Set a root password (System > Administration).
5. Set the timezone (System > System). Blocked times use it.
6. Modem/ISP cable goes in the Netgear's yellow Internet port (DHCP works out of the box).

## 2. Install the portal (SSH from the wired PC: `ssh root@192.168.1.1`)
```
wget -O- https://raw.githubusercontent.com/hahaha26719-stack/photo/captive-portal/openwrt/install.sh | sh
sh /tmp/captive-portal/setup.sh
```
Admin panel: `http://192.168.1.1:8080/admin` from a wired PC.
Create accounts such as `teacher` and `student`; many devices can share one login.

Undo: `sh /opt/captive-portal/uninstall.sh`. Logs: `logread -e python | tail -30`.
