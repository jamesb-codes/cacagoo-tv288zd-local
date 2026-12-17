#!/bin/sh
# Pure-shell MQTT publisher for the Cacagoo TV-288ZD local setup.
# Publishes Home Assistant MQTT auto-discovery + a heartbeat of camera state,
# using only BusyBox `nc` (no mosquitto client, no extra binary).
# Config: /home/camcfg/mqtt  (shell KEY=VALUE):
#   MQTT_ENABLE=1
#   MQTT_HOST=192.168.1.10     (your broker, e.g. Home Assistant's Mosquitto)
#   MQTT_PORT=1883
#   MQTT_USER=camera           (optional)
#   MQTT_PASS=...              (optional)
#   MQTT_INTERVAL=30           (seconds between heartbeats)
HK=/home/camlocal; CFG=/home/camcfg; BB="$HK/busybox"
[ -f "$CFG/mqtt" ] && . "$CFG/mqtt" 2>/dev/null
[ "${MQTT_ENABLE:-0}" = 1 ] || exit 0
MH=${MQTT_HOST}; MP=${MQTT_PORT:-1883}; IV=${MQTT_INTERVAL:-30}
[ -n "$MH" ] || exit 0
echo $$ > /tmp/mqtt.pid                 # so the console can stop/restart us
trap 'rm -f /tmp/mqtt.pid' EXIT INT TERM

MAC=$(cat /sys/class/net/wlan0/address 2>/dev/null | tr -d ':')
[ -n "$MAC" ] || MAC=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*HWaddr \([0-9A-Fa-f:]*\).*/\1/p' | tr -d ':')
NODE="cacagoo_$MAC"
AVAIL="$NODE/availability"
STATE="$NODE/state"

# CR-safe single-value reader (hwcfg.ini is CRLF; a naive read returns "1\r").
getcfg(){ sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null | sed -n 1p | sed 's/[[:cntrl:]]//g; s/[[:space:]]*$//'; }

# --- binary helpers: build an MQTT packet in $PK, send via nc ---
putb(){ printf "\\$(printf '%03o' "$1")" >> "$PK"; }                 # one raw byte
puts(){ s="$1"; n=${#s}; putb $((n/256)); putb $((n%256)); printf '%s' "$s" >> "$PK"; }  # 16-bit len + string
putlen(){ n=$1; while :; do d=$((n%128)); n=$((n/128)); [ "$n" -gt 0 ] && d=$((d|128)); putb "$d"; [ "$n" -gt 0 ] || break; done; }

mqtt_session(){  # reads publish requests on stdin: lines "retain<TAB>topic<TAB>payload"
  PK=/tmp/mqtt.conn.$$; : > "$PK"
  # CONNECT variable header + payload into a temp, then frame it
  CB=/tmp/mqtt.cb.$$; : > "$CB"; PKSAVE="$PK"; PK="$CB"
  puts "MQTT"; putb 4                      # protocol name + level 4 (3.1.1)
  CF=2                                      # clean session
  [ -n "$MQTT_USER" ] && CF=$((CF|128))
  [ -n "$MQTT_PASS" ] && CF=$((CF|64))
  putb "$CF"; putb 0; putb 60              # connect flags, keepalive=60
  puts "$NODE"                             # client id
  [ -n "$MQTT_USER" ] && puts "$MQTT_USER"
  [ -n "$MQTT_PASS" ] && puts "$MQTT_PASS"
  PK="$PKSAVE"
  putb 16; putlen "$(wc -c < "$CB")"; cat "$CB" >> "$PK"; rm -f "$CB"   # 0x10 CONNECT
  # PUBLISH frames
  while IFS="	" read -r RET TOP PAY; do
    [ -n "$TOP" ] || continue
    VB=/tmp/mqtt.vb.$$; : > "$VB"; PKSAVE="$PK"; PK="$VB"
    puts "$TOP"; printf '%s' "$PAY" >> "$VB"         # topic + payload (QoS0, no pkt id)
    PK="$PKSAVE"
    H=$((48)); [ "$RET" = 1 ] && H=$((H|1))          # 0x30 PUBLISH, retain bit
    putb "$H"; putlen "$(wc -c < "$VB")"; cat "$VB" >> "$PK"; rm -f "$VB"
  done
  putb 224; putb 0                                    # DISCONNECT
  "$BB" nc "$MH" "$MP" < "$PK" >/dev/null 2>&1 &
  np=$!; sleep 3; kill "$np" 2>/dev/null
  rm -f "$PK"
}

DEV="{\"ids\":[\"$NODE\"],\"name\":\"Cacagoo TV-288ZD ($MAC)\",\"mf\":\"Cacagoo\",\"mdl\":\"TV-288ZD-2MP\",\"sw\":\"local console\"}"

disco(){  # $1 obj_id  $2 name  $3 extra-json
  T="homeassistant/sensor/$NODE/$1/config"
  P="{\"name\":\"$2\",\"uniq_id\":\"${NODE}_$1\",\"stat_t\":\"$STATE\",\"avty_t\":\"$AVAIL\",\"exp_aft\":$((IV*3)),\"val_tpl\":\"{{ value_json.$1 }}\",$3\"dev\":$DEV}"
  printf '1\t%s\t%s\n' "$T" "$P"
}

# A camera feature flag as a Home Assistant entity.  $1 obj_id  $2 name  $3 icon.
# If MQTT_CONTROL=1 we publish a controllable SWITCH (command topic handled by
# mqtt-sub.sh) and clear any stale read-only copy; otherwise a read-only
# BINARY_SENSOR (and clear any stale switch). Either way the setting is surfaced.
discofeat(){
  if [ "${MQTT_CONTROL:-0}" = 1 ]; then
    printf '1\thomeassistant/binary_sensor/%s/%s/config\t\n' "$NODE" "$1"
    P="{\"name\":\"$2\",\"uniq_id\":\"${NODE}_$1\",\"stat_t\":\"$STATE\",\"cmd_t\":\"$NODE/$1/set\",\"val_tpl\":\"{{ value_json.$1 }}\",\"pl_on\":\"1\",\"pl_off\":\"0\",\"qos\":0,\"avty_t\":\"$AVAIL\",\"ic\":\"$3\",\"ent_cat\":\"config\",\"dev\":$DEV}"
    printf '1\thomeassistant/switch/%s/%s/config\t%s\n' "$NODE" "$1" "$P"
  else
    printf '1\thomeassistant/switch/%s/%s/config\t\n' "$NODE" "$1"
    P="{\"name\":\"$2\",\"uniq_id\":\"${NODE}_$1\",\"stat_t\":\"$STATE\",\"val_tpl\":\"{{ value_json.$1 }}\",\"pl_on\":\"1\",\"pl_off\":\"0\",\"avty_t\":\"$AVAIL\",\"ic\":\"$3\",\"ent_cat\":\"diagnostic\",\"dev\":$DEV}"
    printf '1\thomeassistant/binary_sensor/%s/%s/config\t%s\n' "$NODE" "$1" "$P"
  fi
}

# publish discovery once per boot (retained), then heartbeat forever
{
  disco signal "WiFi signal" "\"unit_of_meas\":\"%\",\"ic\":\"mdi:wifi\",\"stat_cla\":\"measurement\","
  disco rssi   "WiFi level"  "\"ic\":\"mdi:signal\",\"stat_cla\":\"measurement\","
  disco uptime "Uptime"      "\"unit_of_meas\":\"s\",\"dev_cla\":\"duration\",\"stat_cla\":\"total_increasing\",\"ic\":\"mdi:timer-outline\","
  disco ip     "IP address"  "\"ic\":\"mdi:ip-network\",\"ent_cat\":\"diagnostic\","
  discofeat onvif "ONVIF"             "mdi:cctv"
  discofeat ptz   "PTZ"               "mdi:axis-arrow"
  discofeat osd   "Time overlay (OSD)" "mdi:clock-digital-outline"
  discofeat track "Auto-tracking"     "mdi:crosshairs-gps"
  discofeat flip  "Image rotated 180" "mdi:flip-vertical"
} | mqtt_session

while :; do
  IP=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
  LQ=$(iwconfig wlan0 2>/dev/null | sed -n 's/.*Link Quality[=:]\([0-9]*\)\/\([0-9]*\).*/\1 \2/p')
  QP=$(echo "$LQ" | cut -d' ' -f1); QT=$(echo "$LQ" | cut -d' ' -f2)
  SIG=0; [ -n "$QP" ] && [ -n "$QT" ] && [ "$QT" -gt 0 ] 2>/dev/null && SIG=$((QP*100/QT))
  RSSI=$(iwconfig wlan0 2>/dev/null | sed -n 's/.*Signal level[=:]\(-*[0-9]*\).*/\1/p'); [ -n "$RSSI" ] || RSSI=0
  UP=$(cut -d. -f1 /proc/uptime 2>/dev/null); [ -n "$UP" ] || UP=0
  HW=/home/hwcfg.ini
  g_onvif=$(getcfg $HW support_onvif); [ "$g_onvif" = 1 ] || g_onvif=0
  g_ptz=$(getcfg $HW support_ptz);     [ "$g_ptz" = 1 ] || g_ptz=0
  g_osd=$(getcfg $HW show_osd_time);   [ "$g_osd" = 1 ] || g_osd=0
  g_toff=$(getcfg $HW autotrackingoff); g_track=1; [ "$g_toff" = 1 ] && g_track=0   # HA shows tracking ENABLED
  g_flip=$(getcfg /home/config.cfg cameraratote); [ "$g_flip" = 1 ] || g_flip=0
  JSON="{\"signal\":$SIG,\"rssi\":$RSSI,\"uptime\":$UP,\"ip\":\"$IP\",\"onvif\":$g_onvif,\"ptz\":$g_ptz,\"osd\":$g_osd,\"track\":$g_track,\"flip\":$g_flip}"
  { printf '0\t%s\t%s\n' "$AVAIL" "online"
    printf '0\t%s\t%s\n' "$STATE" "$JSON"; } | mqtt_session
  sleep "$IV"
done
