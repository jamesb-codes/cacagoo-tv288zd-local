# Security review — Cacagoo TV-288ZD-2MP (local setup)

**Overall:** this camera's stock `p2pcam` firmware is a single closed binary that
serves RTSP, the web UI, the cloud client and WiFi management together. Several of
its interfaces have no real authentication and cannot be fixed from outside the
binary. Therefore the **primary security control is network isolation** — keep the
camera on a locked-down VLAN (or behind a WireGuard travel router) with **no
internet** and no access from trusted networks except what you explicitly allow.
The scripts here harden what is reachable and remove the cloud; they do not make
the stock app itself trustworthy.

## Addressed by this project
- **Web console authentication** — the console on `:8080` now requires HTTP basic
  auth. Default `admin:admin`, and the console shows a red warning until the
  password is changed (first-run). *Set it immediately.*
- **Cloud phone-home** — `icloseli`/`arcsoft` hosts are null-routed, and the VLAN
  has no internet anyway.
- **WiFi drop-outs** — 8188fu power-save disabled; no reboot-loop watchdog.

## Known weaknesses (ranked)

1. **Root password is the public `cxlinux`** (from the gk7102-hack project). Anyone
   who knows the method can telnet in as root until you change it. **Change it**
   via the console (Passwords → root). HIGH until done.
2. **Telnet (port 23) is open and cleartext** with root login — it is the only shell.
   No SSH server is installed: dropbear is ~350 KB and the ~5 MB flash has no room for
   it, and telnet is enough to administer a camera that lives on an isolated VLAN.
   Credentials and session are sniffable on that segment, so keep the camera isolated
   and reach it only from trusted management hosts. MEDIUM (LAN-only).
3. **ONVIF is unauthenticated.** Anyone on the same network segment can change
   camera settings via `POST /onvif/device_service` (e.g. `SetHostname`) with no
   credentials. This is in the closed `p2pcam` binary and cannot be fixed here.
   Mitigation: VLAN isolation. MEDIUM.
4. **RTSP has no password** (`admin` / blank). Anyone on the segment can watch the
   stream. Also baked into `p2pcam`; not changeable here. Mitigation: VLAN
   isolation. MEDIUM.
5. **Fallback-AP passphrase = the camera's MAC** (as requested). The MAC is printed
   on the device and is derivable from the AP's over-the-air BSSID, so this is a
   weak WPA2 secret against a local attacker. Acceptable for a short-lived setup AP;
   use a stronger `camcfg/ap_pass` if you want real protection. LOW–MEDIUM.
6. **Web console CGI does not strictly validate input.** It is behind basic auth and
   runs as root anyway, but a crafted SSID/password containing quotes could corrupt
   `cls.conf`/`wpa_supplicant.conf`. Low risk (authenticated). LOW.
7. **Captive-portal `dnsd`** answers every query with `192.168.200.1`. Only runs in
   fallback-AP mode and only serves AP clients. INFORMATIONAL.
8. **Flash is small** (~5 MB JFFS2). Not a security issue but a reliability one —
   when full, JFFS2 writes can fail silently. This is why BusyBox is a trimmed
   ~320 KB musl build (not ~1.1 MB) and the voice pack is shrunk to a beep; the
   installer also removes the obsolete `/home/hack` layout. Keep `/home` lean.
   INFORMATIONAL.

## Recommended deployment
- Camera on an **IoT VLAN with no internet** and no inbound from the internet.
- Reach the console only from your management VLAN/VPN (e.g. a single firewall rule
  to `:8080`), never exposed to the internet.
- Remote use via a **WireGuard tunnel**, not a port-forward.
- Change the root password and the web-console password on first run.
