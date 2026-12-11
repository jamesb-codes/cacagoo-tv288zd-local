#!/bin/sh
# Install/update the local setup into /home. Called by debug_cmd.sh with $1 = card root.
# Safe to re-run (idempotent). Minimises flash use (voice pack shrunk to a beep).
SD="$1"; [ -d "$SD/home" ] || { echo "no payload at $SD/home"; exit 1; }
HK=/home/hack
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

# 2) busybox (httpd/dnsd/cryptpw): remove old first to free space, copy, verify size.
rm -f "$HK/busybox"; sync
cp "$SD/bin/busybox" "$HK/busybox"; chmod 755 "$HK/busybox"; sync
WANT=$(wc -c < "$SD/bin/busybox"); GOT=$(wc -c < "$HK/busybox")
if [ "$WANT" != "$GOT" ]; then echo "WARNING: busybox truncated ($GOT/$WANT) - flash full"; fi

# 3) SSH helper + root/cloud-block files
cp "$SD/bin/dropbearmulti" "$HK/dropbearmulti" 2>/dev/null && chmod 755 "$HK/dropbearmulti"
cp "$SD/bin/dropbear_ecdsa_host_key" "$HK/dropbear_ecdsa_host_key" 2>/dev/null
for f in hosts passwd shadow group; do cp "$SD/etc/$f" "$HK/etc/$f"; done

# 4) Payload -> /home
cp "$SD/home/custom_init.sh"            /home/custom_init.sh;        chmod 755 /home/custom_init.sh
cp "$SD/home/hack/fallback-ap.sh"       "$HK/fallback-ap.sh";        chmod 755 "$HK/fallback-ap.sh"
cp "$SD/home/hack/www/index.html"       "$HK/www/index.html"
cp "$SD/home/hack/www/cgi-bin/api"      "$HK/www/cgi-bin/api";       chmod 755 "$HK/www/cgi-bin/api"

# 5) Config defaults (never clobber existing user settings)
[ -s /home/camcfg/httpd.conf ] || printf '/:admin:admin\n' > /home/camcfg/httpd.conf
[ -s /home/camcfg/ap_ssid ]    || printf 'CloudCam-Setup' > /home/camcfg/ap_ssid
[ -s /home/camcfg/ap_pass ]    || { cat /sys/class/net/wlan0/address 2>/dev/null | tr -d ':' > /home/camcfg/ap_pass; }
# WiFi creds: if the card carries camcfg/cls.conf (e.g. a per-camera prep), install it.
[ -f "$SD/home/camcfg/cls.conf" ] && [ ! -s /home/camcfg/cls.conf ] && cp "$SD/home/camcfg/cls.conf" /home/camcfg/cls.conf

sync
echo "install.sh complete"
exit 0
