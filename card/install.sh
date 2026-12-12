#!/bin/sh
# Install/update the local setup into /home. Called by debug_cmd.sh with $1 = card root.
# Safe to re-run (idempotent). Minimises flash use (voice pack shrunk to a beep).
SD="$1"; [ -d "$SD/home" ] || { echo "no payload at $SD/home"; exit 1; }
HK=/home/camlocal
BB="$SD/bin/busybox"
mkdir -p "$HK/www/cgi-bin" "$HK/etc" /home/camcfg

# 1) Free flash: shrink the stock voice pack to a beep (also gives beep-on-connect).
if [ -f /home/VOICE.tgz ] && [ "$(wc -c < /home/VOICE.tgz 2>/dev/null)" -gt 50000 ]; then
  cd /tmp && rm -rf _v && mkdir _v && cd _v \
    && "$BB" tar xzf /home/VOICE.tgz 2>/dev/null && cd VOICE 2>/dev/null \
    && { for f in *.wav; do [ "$f" = di.wav ] || cp -f di.wav "$f"; done; \
         cd /tmp/_v; "$BB" tar czf /home/VOICE.new VOICE && mv /home/VOICE.new /home/VOICE.tgz; }
  cd /
fi

# 2) Reclaim flash from obsolete installs: the old /home/hack layout held a full
#    1.1MB BusyBox + a ~350KB SSH server (dropbear). Both are gone now - the trimmed
#    BusyBox has httpd and telnet root is enough - so drop the whole legacy dir.
#    Flash is only ~5MB JFFS2, so this reclaim is what makes everything else fit.
[ "$HK" = /home/hack ] || rm -rf /home/hack 2>/dev/null
rm -f "$HK/dropbearmulti" "$HK/dropbear_ecdsa_host_key"; sync

# 3) busybox (trimmed: httpd/cryptpw/base64/tar/nc/dnsd). Remove old first, verify size.
rm -f "$HK/busybox"; sync
cp "$SD/bin/busybox" "$HK/busybox"; chmod 755 "$HK/busybox"; sync
WANT=$(wc -c < "$SD/bin/busybox"); GOT=$(wc -c < "$HK/busybox")
if [ "$WANT" != "$GOT" ]; then echo "WARNING: busybox truncated ($GOT/$WANT) - flash full"; fi

# 4) root/cloud-block files
for f in hosts passwd shadow group; do cp "$SD/etc/$f" "$HK/etc/$f"; done

# 5) Payload -> /home
cp "$SD/home/custom_init.sh"            /home/custom_init.sh;        chmod 755 /home/custom_init.sh
cp "$SD/home/camlocal/fallback-ap.sh"       "$HK/fallback-ap.sh";        chmod 755 "$HK/fallback-ap.sh"
cp "$SD/home/camlocal/mqtt.sh"              "$HK/mqtt.sh"                2>/dev/null; [ -f "$HK/mqtt.sh" ] && chmod 755 "$HK/mqtt.sh"
cp "$SD/home/camlocal/www/index.html"       "$HK/www/index.html"
cp "$SD/home/camlocal/www/cgi-bin/api"      "$HK/www/cgi-bin/api";       chmod 755 "$HK/www/cgi-bin/api"

# 6) Config defaults (never clobber existing user settings)
[ -s /home/camcfg/httpd.conf ] || printf '/:admin:admin\n' > /home/camcfg/httpd.conf
[ -s /home/camcfg/ap_ssid ]    || printf 'CloudCam-Setup' > /home/camcfg/ap_ssid
[ -s /home/camcfg/ap_pass ]    || { cat /sys/class/net/wlan0/address 2>/dev/null | tr -d ':' > /home/camcfg/ap_pass; }
# WiFi creds: if the card carries camcfg/cls.conf (e.g. a per-camera prep), install it.
[ -f "$SD/home/camcfg/cls.conf" ] && [ ! -s /home/camcfg/cls.conf ] && cp "$SD/home/camcfg/cls.conf" /home/camcfg/cls.conf

# 6b) First-run onboarding: if no WiFi is configured yet (fresh camera), enable the
#     fallback AP so the user can join 'CloudCam-Setup' and set WiFi from the console.
#     Harmless once WiFi works - the AP only comes up after ~3 min of no network.
if [ ! -s /home/wpa_supplicant.conf ] && [ ! -s /home/cls.conf ] && [ ! -s /home/camcfg/cls.conf ]; then
  : > /home/camcfg/ap_enable
fi

# 7) Bring the console up immediately (so a recovery insert fixes a dead console
#    without waiting for the next reboot). custom_init.sh handles it on later boots.
sync
if [ -x "$HK/busybox" ]; then killall httpd 2>/dev/null; "$HK/busybox" httpd -p 8080 -h "$HK/www" -c /home/camcfg/httpd.conf 2>/dev/null; fi
echo "install.sh complete"
exit 0
