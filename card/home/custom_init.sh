#!/bin/sh
#############################
# GPIO PINS CONFIGURATION
#############################
#wifi Power, or YIYUAN 4G reset ---
# BB is a trimmed BusyBox (httpd/cryptpw/base64/tar/nc) built just for this camera;
# the stock /bin/busybox lacks httpd. Keep /home lean - flash is ~5MB JFFS2.
HK=/home/camlocal; CFG=/home/camcfg; LOG=/home/custom_init.log; BB="$HK/busybox"
mkdir -p "$CFG"
echo "ci v9 start up=$(cat /proc/uptime 2>/dev/null)" >> $LOG 2>&1

# 0) apply a persisted hostname (set from the console)
[ -s "$CFG/hostname" ] && hostname "$(cat "$CFG/hostname")" 2>/dev/null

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

# 4b) MQTT status publisher -> Home Assistant discovery (opt-in: needs camcfg/mqtt)
[ -x "$HK/mqtt.sh" ] && [ -f "$CFG/mqtt" ] && { sh "$HK/mqtt.sh" >/dev/null 2>&1 & }

# 5) background: power-save belt, NTP, and a CONSERVATIVE no-network fallback AP
(
  [ -f /tmp/apwatch.lock ] && exit 0; : > /tmp/apwatch.lock
  n=0; while [ ! -e /sys/class/net/wlan0 ] && [ $n -lt 40 ]; do sleep 1; n=$((n+1)); done
  iwconfig wlan0 power off 2>/dev/null
  echo 0 > /sys/module/8188fu/parameters/rtw_power_mgnt 2>/dev/null
  ( sleep 20
    NTP=$(cat "$CFG/ntp" 2>/dev/null); [ -z "$NTP" ] && NTP=$(route -n 2>/dev/null | awk '$1=="0.0.0.0"{print $2; exit}')
    [ -n "$NTP" ] && ntpd -q -n -p "$NTP" 2>/dev/null; hwclock -w 2>/dev/null ) &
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
echo "ci v9 done up=$(cat /proc/uptime 2>/dev/null)" >> $LOG 2>&1
exit 0
