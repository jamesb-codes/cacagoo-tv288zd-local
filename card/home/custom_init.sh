#!/bin/sh
#############################
# GPIO PINS CONFIGURATION
#############################
#wifi Power, or YIYUAN 4G reset ---
# BB is a trimmed BusyBox (httpd/cryptpw/base64/tar/nc) built just for this camera;
# the stock /bin/busybox lacks httpd. Keep /home lean - flash is ~5MB JFFS2.
HK=/home/camlocal; CFG=/home/camcfg; LOG=/home/custom_init.log; BB="$HK/busybox"
mkdir -p "$CFG"
echo "ci v10 start up=$(cat /proc/uptime 2>/dev/null)" >> $LOG 2>&1

# 0) apply a persisted hostname (set from the console)
[ -s "$CFG/hostname" ] && hostname "$(cat "$CFG/hostname")" 2>/dev/null

# 0b) timezone (UK/GMT-BST by default). Affects date, logs and the NTP step so the
# system clock reads local time. NOTE: the p2pcam OSD time overlay is a separate
# setting in the camera app, not this; this only covers the Linux side.
[ -s "$CFG/TZ" ] || printf 'GMT0BST,M3.5.0/1,M10.5.0\n' > "$CFG/TZ"
TZ="$(cat "$CFG/TZ" 2>/dev/null)"; export TZ
cp -f "$CFG/TZ" /etc/TZ 2>/dev/null

# 1) persistent root login first
for f in passwd shadow group hosts; do [ -f "$HK/etc/$f" ] && mount --bind "$HK/etc/$f" "/etc/$f" 2>/dev/null; done
[ -f "$CFG/shadow" ] && mount --bind "$CFG/shadow" /etc/shadow 2>/dev/null

# 2) WiFi driver, power-save OFF
if ! grep -q 8188fu /proc/modules 2>/dev/null; then
  if command -v unlzma >/dev/null 2>&1; then unlzma -c /home/drv/8188fu.ko.lzma > /tmp/8188fu.ko 2>/dev/null && insmod /tmp/8188fu.ko rtw_power_mgnt=0 rtw_ips_mode=0 rtw_enusbss=0 2>/dev/null; fi
  grep -q 8188fu /proc/modules 2>/dev/null || insmod /home/drv/8188fu.ko.lzma 2>/dev/null
fi

# 3) wifi creds to p2pcam (station mode, no cloud)
[ -f "$CFG/cls.conf" ] && cp -f "$CFG/cls.conf" /home/cls.conf 2>/dev/null
[ -f "$HK/cls.conf" ] && [ ! -f "$CFG/cls.conf" ] && cp -f "$HK/cls.conf" /home/cls.conf 2>/dev/null

# 4) web console with BASIC AUTH (default admin:admin until changed on first run)
[ -s "$CFG/httpd.conf" ] || printf '/:admin:admin\n' > "$CFG/httpd.conf"
if [ -x "$BB" ]; then killall httpd 2>/dev/null; "$BB" httpd -p 8080 -h "$HK/www" -c "$CFG/httpd.conf" 2>/dev/null; fi

# 4b) MQTT -> Home Assistant (status publisher + command subscriber) are started
# in the background block below, AFTER wlan0 has an IP. Starting them this early,
# before the network/MAC are up, left the publisher dead at boot.

# 5) background: power-save belt, NTP, and a CONSERVATIVE no-network fallback AP
(
  [ -f /tmp/apwatch.lock ] && exit 0; : > /tmp/apwatch.lock
  n=0; while [ ! -e /sys/class/net/wlan0 ] && [ $n -lt 40 ]; do sleep 1; n=$((n+1)); done
  iwconfig wlan0 power off 2>/dev/null
  echo 0 > /sys/module/8188fu/parameters/rtw_power_mgnt 2>/dev/null
  # MQTT -> Home Assistant: supervise after wlan0 has an IP. mqtt.sh runs reliably
  # once the system is up but has been seen to die if started in the early-boot
  # window, so respawn whichever of the publisher/subscriber is not alive (checked
  # via their /tmp pidfiles). Both self-exit unless opted in via camcfg/mqtt
  # (MQTT_ENABLE for the publisher, MQTT_CONTROL for the subscriber).
  ( m=0; while [ $m -lt 45 ]; do
      [ -n "$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')" ] && break
      sleep 1; m=$((m+1))
    done
    [ -f "$CFG/mqtt" ] || exit 0
    while :; do
      if [ -f "$HK/mqtt.sh" ] && ! { [ -f /tmp/mqtt.pid ] && kill -0 "$(cat /tmp/mqtt.pid 2>/dev/null)" 2>/dev/null; }; then
        sh "$HK/mqtt.sh" >/dev/null 2>&1 &
      fi
      if [ -f "$HK/mqtt-sub.sh" ] && ! { [ -f /tmp/mqtt-sub.pid ] && kill -0 "$(cat /tmp/mqtt-sub.pid 2>/dev/null)" 2>/dev/null; }; then
        sh "$HK/mqtt-sub.sh" >/dev/null 2>&1 &
      fi
      sleep 30
    done
  ) &
  # NTP: the camera has no RTC (boots at 1970) and no native/BB-stock ntp client,
  # so BB provides ntpd. Use camcfg/ntp if set, else the default gateway - which is
  # reachable both at home (192.168.40.1) and on the van (10.110.40.1). Retry until
  # the clock is sane, because WiFi may not be up yet at +20s.
  ( sleep 20
    i=0
    while [ $i -lt 20 ]; do
      NTP=$(cat "$CFG/ntp" 2>/dev/null)
      [ -z "$NTP" ] && NTP=$(route -n 2>/dev/null | awk '$1=="0.0.0.0"{print $2; exit}')
      [ -n "$NTP" ] && [ -x "$BB" ] && "$BB" ntpd -q -n -p "$NTP" >/dev/null 2>&1
      Y=$("$BB" date -u +%Y 2>/dev/null)
      [ "${Y:-0}" -ge 2020 ] 2>/dev/null && { echo "ntp ok $("$BB" date) via ${NTP}" >> $LOG 2>&1; break; }
      i=$((i+1)); sleep 15
    done ) &
  # Only fall back to AP after ~3 min of CONTINUOUS no-IP, and only if enabled.
  bad=0
  while true; do
    IP=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
    if [ -n "$IP" ] && [ "$IP" != "192.168.200.1" ]; then bad=0; else bad=$((bad+1)); fi
    if [ $bad -ge 36 ] && [ -x "$HK/fallback-ap.sh" ] && [ -f "$CFG/ap_enable" ]; then
      IP=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
      if [ -z "$IP" ] || [ "$IP" = "192.168.200.1" ]; then
        echo "no-IP ${bad}x -> fallback AP up=$(cat /proc/uptime 2>/dev/null)" >> $LOG 2>&1
        sh "$HK/fallback-ap.sh" >> $LOG 2>&1; break
      fi
      bad=0
    fi
    sleep 5
  done
) &
echo "ci v10 done up=$(cat /proc/uptime 2>/dev/null)" >> $LOG 2>&1
exit 0
