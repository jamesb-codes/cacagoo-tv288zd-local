# Cacagoo TV-288ZD-2MP — local, cloud-free operation

Scripts to run a **Cacagoo TV-288ZD-2MP** pan/tilt WiFi camera (Goke **GK7102S**
SoC, Realtek **RTL8188FU** WiFi, stock `p2pcam` firmware) **with no cloud, no SD
card left in, and no phone app** — plus a small web console.

These run on top of the **stock firmware** (no reflash). They install into the
camera's writable `/home` (JFFS2) and are launched each boot by the stock
`/home/start.sh`, which runs `/home/custom_init.sh`.

> The firmware is not reflashed. OpenIPC for GK7102S has a known, unverified
> `wpa_supplicant`/8188fu issue and the camera is WiFi-only with no console, so a
> bad flash would be unrecoverable. We work *with* the stock `p2pcam` instead.

## What it does

- **Joins WiFi itself at boot** via `cls.conf` (p2pcam's own station-mode config),
  so it never drops into cloud "setup mode" when the cloud is unreachable.
- **Disables the 8188fu power-save** (`rtw_power_mgnt=0`) that otherwise drops the
  radio and never wakes it.
- **Blocks the cloud** (`icloseli` / `arcsoft` null-routed in `/etc/hosts`).
- **Web console** on `:8080` (BusyBox `httpd`, HTTP basic auth): device details
  (IP, RTSP, ONVIF, SSH), and config for WiFi, NTP, camera feature toggles
  (PTZ / ONVIF / OSD / auto-track), and the web + SSH passwords.
- **Voice → beep**: the spoken voice pack is rebuilt to the `di.wav` beep, so the
  camera beeps on connect instead of talking.
- **Secure fallback AP + captive portal** (`fallback-ap.sh`): only if WiFi is lost
  for a sustained period, it raises a WPA2 AP `CloudCam-Setup` (passphrase from
  `camcfg/ap_pass`) on `192.168.200.1` with DHCP + `dnsd` captive DNS so any page
  opens the console. Disabled unless `camcfg/ap_enable` exists.

## Layout on the camera

```
/home/custom_init.sh          # boot hook (this repo)
/home/hack/busybox            # BusyBox with httpd/dnsd/cryptpw (from gk7102-hack)
/home/hack/fallback-ap.sh     # fallback AP + captive portal
/home/hack/www/               # web console (index.html + cgi-bin/api)
/home/hack/etc/{hosts,passwd,shadow,group}   # cloud-block + root login
/home/camcfg/                 # runtime config (see camcfg.example/)
  cls.conf    wifi creds for p2pcam       (DO NOT COMMIT — has WiFi password)
  ap_ssid     fallback AP SSID
  ap_pass     fallback AP WPA2 passphrase (per camera)
  ap_enable   presence enables the fallback AP
  httpd.conf  web console basic-auth  (/:user:pass)
  ntp         NTP server (blank = gateway)
  shadow      overrides root password
```

`busybox` and the `hack/` helpers come from the
[`dc35956/gk7102-hack`](https://github.com/dc35956/gk7102-hack) SD project, which
is how root is obtained in the first place (SD card, no soldering).

## Install (summary)

1. Get root via the gk7102-hack SD card (telnet/SSH `root`, default `cxlinux`).
2. Copy this repo's files into `/home` and `/home/hack/` (BusyBox too).
3. Create `/home/camcfg/` from `camcfg.example/` with your real values.
4. Rebuild `/home/VOICE.tgz` to beep-only.
5. Reboot; the camera joins WiFi on its own, cloud-free.

**Flash is tiny (~5 MB).** Keep `/home` lean (the beep-only `VOICE.tgz` is ~2 KB
vs ~500 KB stock).

See [`SECURITY.md`](SECURITY.md) for the threat model and known weaknesses — this
camera's stock app is fundamentally insecure (unauthenticated ONVIF/RTSP), so
**network isolation on a locked-down VLAN is the primary control.**
