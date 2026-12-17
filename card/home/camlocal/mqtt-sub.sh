#!/bin/sh
# Pure-shell MQTT *subscriber* for the Cacagoo TV-288ZD local setup.
# Lets Home Assistant TOGGLE camera settings (the switches published by mqtt.sh).
# It subscribes to  <node>/+/set , maps the topic to a camera flag, writes it, and
# reboots so p2pcam/the app re-reads it (every one of these flags is startup-only).
#
# Only BusyBox `nc` + base tools (dd, awk, sed) are used - no mosquitto client.
# Inbound MQTT frames are parsed by capturing nc's output to a file and decoding
# bytes with an awk ord-table (shell cannot hold NUL / high bytes); topic and
# payload are ASCII so they live safely in shell vars.
#
# SAFETY - why this can never cause a reboot loop:
#   * We subscribe at QoS 0 with a clean session, so the broker never queues or
#     re-delivers a command: each HA toggle is seen at most once.
#   * apply() is IDEMPOTENT: if the flag already holds the requested value it is a
#     no-op and does NOT reboot. So even a duplicate/stray command cannot loop.
#   * Control is a separate opt-in (MQTT_CONTROL=1) on top of MQTT_ENABLE.
#
# Config: /home/camcfg/mqtt  (shell KEY=VALUE) - shared with mqtt.sh. Needs:
#   MQTT_ENABLE=1  MQTT_CONTROL=1  MQTT_HOST=...  MQTT_PORT=1883  [MQTT_USER/PASS]
HK=/home/camlocal; CFG=/home/camcfg; BB="$HK/busybox"
[ -f "$CFG/mqtt" ] && . "$CFG/mqtt" 2>/dev/null
[ "${MQTT_ENABLE:-0}" = 1 ]  || exit 0
[ "${MQTT_CONTROL:-0}" = 1 ] || exit 0
MH=$MQTT_HOST; MP=${MQTT_PORT:-1883}
[ -n "$MH" ] || exit 0

echo $$ > /tmp/mqtt-sub.pid
FIFO=/tmp/mqtt-sub.fifo; RX=/tmp/mqtt-sub.rx
cleanup(){ rm -f /tmp/mqtt-sub.pid "$FIFO" "$RX"; }
trap 'cleanup; exit 0' EXIT INT TERM

MAC=$(cat /sys/class/net/wlan0/address 2>/dev/null | sed 's/://g')
[ -n "$MAC" ] || MAC=$(ifconfig wlan0 2>/dev/null | sed -n 's/.*HWaddr \([0-9A-Fa-f:]*\).*/\1/p' | sed 's/://g')
NODE="cacagoo_$MAC"

# CR-safe single-value reader (hwcfg.ini is CRLF; see the console CGI note).
getcfg(){ sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null | sed -n 1p | sed 's/[[:cntrl:]]//g; s/[[:space:]]*$//'; }

# Decode one byte at file offset $2 to its decimal value (0-255).
ordbyte(){ dd bs=1 skip="$2" count=1 if="$1" 2>/dev/null | awk 'BEGIN{for(i=0;i<256;i++)d[sprintf("%c",i)]=i}{printf "%d", d[substr($0,1,1)]}'; }

# --- outbound packet builder (same byte helpers as mqtt.sh) ---
putb(){ printf "\\$(printf '%03o' "$1")" >> "$PK"; }
puts(){ s="$1"; n=${#s}; putb $((n/256)); putb $((n%256)); printf '%s' "$s" >> "$PK"; }
putlen(){ n=$1; while :; do d=$((n%128)); n=$((n/128)); [ "$n" -gt 0 ] && d=$((d|128)); putb "$d"; [ "$n" -gt 0 ] || break; done; }
send(){ cat "$PK" >&3 2>/dev/null; rm -f "$PK"; }   # flush built packet to the socket

# Apply a setting. $1 = HA switch id, $2 = desired 0/1. Idempotent (see SAFETY).
apply(){
  key=$1; want=$2
  case "$key" in
    onvif) f=support_onvif;   file=/home/hwcfg.ini;  sep=" = ";;
    ptz)   f=support_ptz;     file=/home/hwcfg.ini;  sep=" = ";;
    osd)   f=show_osd_time;   file=/home/hwcfg.ini;  sep=" = ";;
    track) f=autotrackingoff; file=/home/hwcfg.ini;  sep=" = "; want=$((1-want));;  # HA "Auto-tracking" ON = autotrackingoff 0
    *) logger -t mqtt-sub "ignore unknown key '$key'"; return;;
  esac
  cur=$(getcfg "$file" "$f"); [ "$cur" = 1 ] || cur=0
  if [ "$want" = "$cur" ]; then logger -t mqtt-sub "$key already $want - no-op"; return; fi
  # Rewrite via grep -v (not sed -i + echo >>): if the file has no trailing newline,
  # ">>" would glue the new key onto the previous one. grep output always ends in \n.
  grep -vE "^[[:space:]]*$f[[:space:]]*=" "$file" > "$file.tmp" 2>/dev/null
  printf '%s%s%s\n' "$f" "$sep" "$want" >> "$file.tmp"; mv "$file.tmp" "$file"; sync
  logger -t mqtt-sub "$key: $f $cur->$want - rebooting to apply"
  (sleep 2; reboot) &
}

# topic "<node>/<key>/set" + payload -> apply
handle(){
  t=$1; p=$2
  case "$t" in "$NODE/"*"/set") key=${t#"$NODE"/}; key=${key%/set} ;; *) return ;; esac
  case "$p" in 1|ON|on|true|TRUE) v=1 ;; 0|OFF|off|false|FALSE) v=0 ;; *) logger -t mqtt-sub "bad payload '$p'"; return ;; esac
  apply "$key" "$v"
}

connect_and_listen(){
  rm -f "$FIFO" "$RX"; mkfifo "$FIFO" 2>/dev/null || return 1
  "$BB" nc "$MH" "$MP" < "$FIFO" > "$RX" 2>/dev/null &
  NCPID=$!
  exec 3>"$FIFO"                     # hold the fifo open so nc keeps the socket up

  # CONNECT (clean session, keepalive 60, client id "<node>_sub")
  CB=/tmp/mqtt-sub.cb; : > "$CB"; PK="$CB"
  puts "MQTT"; putb 4
  CF=2; [ -n "$MQTT_USER" ] && CF=$((CF|128)); [ -n "$MQTT_PASS" ] && CF=$((CF|64))
  putb "$CF"; putb 0; putb 60
  puts "${NODE}_sub"
  [ -n "$MQTT_USER" ] && puts "$MQTT_USER"
  [ -n "$MQTT_PASS" ] && puts "$MQTT_PASS"
  PK=/tmp/mqtt-sub.pk; : > "$PK"
  putb 16; putlen "$(wc -c < "$CB")"; cat "$CB" >> "$PK"; rm -f "$CB"; send

  # SUBSCRIBE  <node>/+/set  (packet id 1, QoS 0)
  SB=/tmp/mqtt-sub.sb; : > "$SB"; PK="$SB"
  putb 0; putb 1                     # packet identifier
  puts "$NODE/+/set"; putb 0         # topic filter + requested QoS 0
  PK=/tmp/mqtt-sub.pk; : > "$PK"
  putb 130; putlen "$(wc -c < "$SB")"; cat "$SB" >> "$PK"; rm -f "$SB"; send
  logger -t mqtt-sub "connected $MH:$MP, subscribed $NODE/+/set"

  # keepalive: PINGREQ (0xC0 0x00) every 45s until nc dies
  ( while kill -0 "$NCPID" 2>/dev/null; do sleep 45; printf '\300\000' >&3 2>/dev/null || break; done ) &
  PINGER=$!

  # parse frames out of the growing RX capture
  off=0
  while kill -0 "$NCPID" 2>/dev/null; do
    sz=$(wc -c < "$RX" 2>/dev/null); sz=${sz:-0}
    while [ "$sz" -gt $((off+1)) ]; do          # need header + >=1 length byte
      ftype=$(ordbyte "$RX" "$off")
      # remaining-length varint
      rl=0; mult=1; lnb=0; o=$((off+1)); ok=1
      while :; do
        [ "$o" -lt "$sz" ] || { ok=0; break; }
        b=$(ordbyte "$RX" "$o"); rl=$((rl + (b%128)*mult)); mult=$((mult*128)); lnb=$((lnb+1)); o=$((o+1))
        [ $((b/128%2)) -eq 0 ] && break
        [ "$lnb" -ge 4 ] && break
      done
      [ "$ok" = 1 ] || break                    # length not fully arrived yet
      total=$((1+lnb+rl))
      [ $((off+total)) -le "$sz" ] || break      # whole frame not here yet
      if [ $((ftype/16)) -eq 3 ]; then           # 0x3x = PUBLISH
        body=$((off+1+lnb))
        tlen=$(( $(ordbyte "$RX" "$body")*256 + $(ordbyte "$RX" $((body+1))) ))
        topic=$(dd bs=1 skip=$((body+2)) count="$tlen" if="$RX" 2>/dev/null)
        plen=$((rl-2-tlen))                       # QoS0 PUBLISH has no packet id
        [ "$plen" -lt 0 ] && plen=0
        payload=$(dd bs=1 skip=$((body+2+tlen)) count="$plen" if="$RX" 2>/dev/null)
        handle "$topic" "$payload"
      fi
      off=$((off+total))
    done
    # keep RX from growing forever once we're caught up
    if [ "$off" = "$sz" ] && [ "$off" -gt 4096 ]; then : > "$RX"; off=0; fi
    sleep 1
  done

  kill "$PINGER" 2>/dev/null; exec 3>&-; kill "$NCPID" 2>/dev/null
  return 0
}

# reconnect forever (nc drops on roaming home<->van, broker restart, etc.)
while :; do
  connect_and_listen
  sleep 10
done
