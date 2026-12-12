#!/bin/sh
# Reproducibly build the trimmed, static, musl-linked BusyBox used by this project
# and drop it into card/bin/ (busybox + busybox.config). Needs Docker.
#
# Why musl + static + trimmed: the GK7102S has only ~5MB of JFFS2 flash. A full
# BusyBox or a glibc-static one is ~1.1MB and will not fit alongside the stock
# p2pcam app. This build enables only the applets the console/fallback-AP/MQTT need,
# links statically against musl (so it needs nothing from the camera's libc), and is
# built non-PIE (the format the stock/gk7102-hack binaries use), landing ~330KB.
#
# Applets: httpd(+basic-auth,+CGI), cryptpw/mkpasswd, base64, tar/gzip/gunzip, nc,
# dnsd, udhcpd, ntpd (SNTP client - the camera has no RTC and no stock ntp client),
# sed/dd/cat/cut/tr/head/wc/printf/grep, ifconfig/route, ash, etc.
set -e
BBVER=1.36.1
OUT="$(cd "$(dirname "$0")/.." && pwd)/card/bin"
mkdir -p "$OUT"

docker run --rm -v "$OUT:/out" python:3.12-slim sh -c '
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq >/dev/null
apt-get install -y --no-install-recommends build-essential bison flex wget bzip2 ca-certificates xz-utils >/dev/null
cd /opt
wget -q -O tc.tgz https://musl.cc/arm-linux-musleabi-cross.tgz
tar xzf tc.tgz
export PATH="/opt/arm-linux-musleabi-cross/bin:$PATH"
cd /tmp
wget -q https://busybox.net/downloads/busybox-'"$BBVER"'.tar.bz2
tar xjf busybox-'"$BBVER"'.tar.bz2
cd busybox-'"$BBVER"'
make allnoconfig >/dev/null 2>&1
SYMS="STATIC LFS HTTPD FEATURE_HTTPD_BASIC_AUTH FEATURE_HTTPD_CGI FEATURE_HTTPD_AUTH_MD5 FEATURE_HTTPD_RANGES BASE64 NC DNSD UDHCPD CUT TR HEAD TAIL CRYPTPW MKPASSWD USE_BB_CRYPT USE_BB_CRYPT_SHA TAR FEATURE_TAR_CREATE FEATURE_TAR_GZIP FEATURE_SEAMLESS_GZ FEATURE_TAR_LONG_OPTIONS GZIP GUNZIP SED DD CAT WC PRINTF ECHO TEST GREP SLEEP RM CP CHMOD MKDIR SYNC LN KILLALL KILL PS LS DATE UPTIME IFCONFIG ROUTE HOSTNAME NTPD ASH SH_IS_ASH FEATURE_SH_STANDALONE"
# NTPD is the SNTP client used to keep the camera clock set from its gateway
# (the camera has no RTC and no stock ntp client). Client only: leave
# FEATURE_NTPD_SERVER off. FEATURE_NTP_AUTH off keeps it small.
for s in $SYMS; do
  if grep -q "^# CONFIG_$s is not set" .config; then sed -i "s/^# CONFIG_$s is not set/CONFIG_$s=y/" .config
  elif ! grep -q "^CONFIG_$s=y" .config; then echo "CONFIG_$s=y" >> .config; fi
done
# Client-only ntpd: force the server + auth sub-options off (their oldconfig
# default is Y, which would bloat the binary).
for s in FEATURE_NTPD_SERVER FEATURE_NTP_AUTH FEATURE_NTPD_CONF; do
  sed -i "s/^CONFIG_$s=y/# CONFIG_$s is not set/" .config
  grep -q "CONFIG_$s" .config || echo "# CONFIG_$s is not set" >> .config
done
sed -i "/^CONFIG_EXTRA_CFLAGS=/d; /^CONFIG_EXTRA_LDFLAGS=/d" .config
echo "CONFIG_EXTRA_CFLAGS=\"-fno-pie -fno-PIE\"" >> .config
echo "CONFIG_EXTRA_LDFLAGS=\"-no-pie -static\"" >> .config
yes "" | make oldconfig >/dev/null 2>&1
make -j"$(nproc)" CROSS_COMPILE=arm-linux-musleabi- >/dev/null 2>&1
arm-linux-musleabi-strip busybox
cp busybox /out/busybox
cp .config /out/busybox.config
echo "built: $(wc -c < busybox) bytes"
'
echo "wrote $OUT/busybox and $OUT/busybox.config"
