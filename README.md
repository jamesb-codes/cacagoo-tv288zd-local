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
  (IP, RTSP, ONVIF, telnet), live WiFi signal + PTZ control pad, and config for
  WiFi, hostname, NTP, camera feature toggles (PTZ / ONVIF / OSD / auto-track /
  **rotate image 180°** for an upside-down / ceiling mount), MQTT, the web and root
  passwords, plus OTA update (upload a `.tar.gz` or paste base64) and reboot.
- **MQTT → Home Assistant** (optional): publishes WiFi signal, level, uptime, IP
  and the feature states as Home Assistant auto-discovered entities, using only
  BusyBox `nc` — no extra binary. With **control** enabled (`MQTT_CONTROL=1`) a
  second pure-shell client (`mqtt-sub.sh`) subscribes to the HA command topics, so
  ONVIF / PTZ / OSD / auto-tracking / image-flip appear as **switches** you can
  toggle from Home Assistant; toggling one writes the flag and reboots the camera
  to apply it (idempotent — a toggle that matches the current value is a no-op, so
  it can never cause a reboot loop). Configure it from the console; see
  `camcfg.example/mqtt`.
- **Voice → beep**: the spoken voice pack is rebuilt to the `di.wav` beep, so the
  camera beeps on connect instead of talking.
- **Secure fallback AP + captive portal** (`fallback-ap.sh`): only if WiFi is lost
  for a sustained period, it raises a WPA2 AP `CloudCam-Setup` (passphrase from
  `camcfg/ap_pass`) on `192.168.200.1` with DHCP + `dnsd` captive DNS so any page
  opens the console. Disabled unless `camcfg/ap_enable` exists.

## Layout on the camera

```
/home/custom_init.sh          # boot hook (this repo)
/home/camlocal/busybox        # trimmed BusyBox: httpd/cryptpw/base64/tar/nc/dnsd (built here)
/home/camlocal/fallback-ap.sh # fallback AP + captive portal
/home/camlocal/mqtt.sh        # MQTT -> Home Assistant publisher (status + feature states)
/home/camlocal/mqtt-sub.sh    # MQTT subscriber -> HA can toggle settings (MQTT_CONTROL=1)
/home/camlocal/www/           # web console (index.html + cgi-bin/api)
/home/camlocal/etc/{hosts,passwd,shadow,group}   # cloud-block + root login
/home/camcfg/                 # runtime config (see camcfg.example/)
  cls.conf    wifi creds for p2pcam       (DO NOT COMMIT — has WiFi password)
  ap_ssid     fallback AP SSID
  ap_pass     fallback AP WPA2 passphrase (per camera)
  ap_enable   presence enables the fallback AP
  httpd.conf  web console basic-auth  (/:user:pass)
  ntp         NTP server (blank = gateway)
  mqtt        MQTT / Home Assistant settings (see camcfg.example/mqtt)
  shadow      overrides root password
```

Root is obtained with the
[`dc35956/gk7102-hack`](https://github.com/dc35956/gk7102-hack) SD method (no
soldering); `card/etc/` and `card/debug_cmd.sh` follow that project. The BusyBox in
`card/bin/` is **not** theirs — it is a small, static, musl-linked build made just
for this project (see **Building the BusyBox** below) so it fits the tiny flash.

## Install (summary)

The easy path is the one-insert card (below). Manually:

1. Get root via the gk7102-hack SD card (telnet `root`, default `cxlinux`).
2. Copy this repo's `card/home/` into `/home` (so helpers land in `/home/camlocal/`)
   and `card/bin/busybox` to `/home/camlocal/busybox`.
3. Create `/home/camcfg/` from `camcfg.example/` with your real values.
4. Rebuild `/home/VOICE.tgz` to beep-only.
5. Reboot; the camera joins WiFi on its own, cloud-free.

**Flash is tiny (~5 MB JFFS2).** Keep `/home` lean — that is why the BusyBox is a
trimmed ~200 KB musl build (a full one is ~1.1 MB) and the voice pack is shrunk to a
~2 KB beep (vs ~500 KB stock).

See [`SECURITY.md`](SECURITY.md) for the threat model and known weaknesses — this
camera's stock app is fundamentally insecure (unauthenticated ONVIF/RTSP), so
**network isolation on a locked-down VLAN is the primary control.**

## One-insert install & SD self-heal (`card/`)

`card/` is a ready-to-write SD card layout that installs everything in a **single
insert**, and doubles as a **self-heal/update** mechanism.

Write `card/`'s contents to the root of a FAT32 microSD, put it in the camera, and
power on. The stock firmware auto-runs `card/debug_cmd.sh`, which:

1. Bootstraps root access (so the camera is reachable even mid-install).
2. Runs `install.sh` **only if** the card's `VERSION` differs from
   `/home/camcfg/installed_version` (or nothing is installed yet) — copying the
   payload into `/home`, restoring BusyBox, shrinking the voice pack to a beep, and
   setting config defaults without clobbering your settings.

Then **remove the card** — normal running is card-out.

**Self-heal / updates (fixes "no network, can't reach the console"):** bump
`VERSION` and update the files under `card/`, write the card, insert it, and power
on. On boot it reinstalls the new version into `/home` — no network or console
needed. Leaving a same-version card in does nothing (idempotent), so it's safe as a
recovery card.

> ⚠️ Keep the card **out** for normal running — card-in boots can still let the
> stock `p2pcam` drop to its setup AP. Use the card to install, update, or recover.

### Per-camera prep
- WiFi: put the camera's credentials in `card/home/camcfg/cls.conf`
  (`[cls_server]` / `ssid = ...` / `passwd = ...`) before writing the card, or set
  WiFi from the console after first boot.
- Fallback-AP password defaults to the camera's MAC; change `card/home/camcfg/ap_pass`
  for a stronger one, and create `card/home/camcfg/ap_enable` to turn the AP on.

## Updating a camera (OTA)

Script/console changes can be pushed to a running camera without the SD card:

1. Publish a **GitHub Release** (tag it, e.g. `v9.1`). The `release-ota` workflow
   builds and attaches `ota-home-<tag>.tgz` (+ a `.b64`) and `card-<tag>.zip`.
2. In the camera console → **Update (OTA)**, either pick the `.tgz` file (uploaded
   as a raw POST) or paste the `.b64`. It extracts into `/home` and reboots.

The OTA payload updates the **scripts/console only**, not the BusyBox binary — if a
release changes `card/bin/busybox`, re-flash that camera with the SD card
(`card-<tag>.zip`). The SD card stays the backup/recovery path.

## Building the BusyBox

`card/bin/busybox` is a trimmed, statically-linked, **musl** ARM build (armv5 soft-float,
runs on the GK7102S' ARM1176). Only the applets this project needs are enabled, so it is
~200 KB instead of ~1.1 MB — the difference between fitting the flash and not. The exact
config used is `card/bin/busybox.config`.

Reproduce it (needs Docker, or adapt the script to a local musl cross-toolchain):

```sh
tools/build-busybox.sh      # builds BusyBox 1.36.1 + prints size/applets
```

BusyBox is GPL-2.0. The upstream source is at <https://busybox.net/>; the build script
and `busybox.config` here are everything needed to reproduce the binary.

## Credits & license

- Root access method, `debug_cmd.sh` bootstrap and `etc/` seed: the
  [`dc35956/gk7102-hack`](https://github.com/dc35956/gk7102-hack) project.
- [BusyBox](https://busybox.net/) (GPL-2.0) — rebuilt here from source.
- Everything else in this repo is provided as-is, under the MIT license (see `LICENSE`),
  with **no warranty**. You are flashing/altering a cheap camera at your own risk.

> ⚠️ The default telnet root password is the public `cxlinux` from the gk7102-hack
> project (shipped in `card/etc/`). **Change it** on first run (console → Passwords).
