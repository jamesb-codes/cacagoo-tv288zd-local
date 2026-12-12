#!/bin/sh
# Auto-run at boot from the SD card by the stock firmware (gk7102 "debug_cmd" hook).
# One-insert installer + SD self-heal updater for the Cacagoo TV-288ZD-2MP local setup.
#
# Normal running is CARD-OUT. Insert a card to (re)install or to recover a camera
# that can't get on the network / reach the console: on boot this installs the
# payload into /home if the card's VERSION differs from what's installed.
LOG=/home/sd_install.log

# Locate this card's root (where VERSION + home/ live). Stock mounts at
# /tmp/mnt/mmc01/0; fall back to a manual mount.
SD=""
for d in /tmp/mnt/mmc01/0 /media /mnt/sd; do
  [ -f "$d/VERSION" ] && [ -d "$d/home" ] && SD="$d" && break
done
if [ -z "$SD" ]; then
  mkdir -p /mnt/sd 2>/dev/null
  # Try the partition node first, then the whole device: some units' kernels never
  # create mmcblk0p1, so the card must be a partitionless (superfloppy) FAT on mmcblk0.
  mount -t vfat /dev/mmcblk0p1 /mnt/sd 2>/dev/null || mount -t vfat /dev/mmcblk0 /mnt/sd 2>/dev/null
  [ -f /mnt/sd/VERSION ] && SD=/mnt/sd
fi
[ -z "$SD" ] && exit 0

echo "debug_cmd: SD=$SD ver=$(cat "$SD/VERSION" 2>/dev/null) up=$(cat /proc/uptime 2>/dev/null)" >> "$LOG" 2>&1

# Bootstrap root access immediately (so a broken camera is still reachable even if
# the install step fails): bind the card's passwd/shadow/group/hosts over /etc.
for f in passwd shadow group hosts; do
  [ -f "$SD/etc/$f" ] && mount --bind "$SD/etc/$f" "/etc/$f" 2>/dev/null
done

# Install / update only when the card's version differs, or nothing is installed.
NEW=$(cat "$SD/VERSION" 2>/dev/null)
CUR=$(cat /home/camcfg/installed_version 2>/dev/null)
if [ "$NEW" != "$CUR" ] || [ ! -x /home/camlocal/busybox ]; then
  echo "installing '$NEW' (was '${CUR:-none}')" >> "$LOG" 2>&1
  if sh "$SD/install.sh" "$SD" >> "$LOG" 2>&1; then
    echo "$NEW" > /home/camcfg/installed_version
    echo "install OK" >> "$LOG" 2>&1
  else
    echo "install FAILED" >> "$LOG" 2>&1
  fi
fi
exit 0
