#!/bin/sh
HK=/home/camlocal; CFG=/home/camcfg; BB="$HK/busybox"; ETC=/tmp/ap
AP_SSID=$(cat "$CFG/ap_ssid" 2>/dev/null); [ -z "$AP_SSID" ] && AP_SSID="CloudCam-Setup"
# AP password: camcfg/ap_pass if set, else the wlan0 MAC without colons (read HERE,
# when wlan0 is up - at install time it may not be, which is why install.sh's copy
# could end up blank). Last resort a static default so the AP is never left open.
AP_PASS=$(cat "$CFG/ap_pass" 2>/dev/null)
[ -z "$AP_PASS" ] && AP_PASS=$(cat /sys/class/net/wlan0/address 2>/dev/null | tr -d ':')
[ -z "$AP_PASS" ] && AP_PASS="configure-me-123"
mkdir -p "$ETC" /var/run/hostapd
killall wpa_supplicant udhcpc 2>/dev/null
ifconfig wlan0 down 2>/dev/null; sleep 1; ifconfig wlan0 up 2>/dev/null
cat > "$ETC/hostapd.conf" <<EOF
interface=wlan0
driver=rtl871xdrv
ssid=$AP_SSID
hw_mode=g
channel=6
ctrl_interface=/var/run/hostapd
wpa=2
auth_algs=1
macaddr_acl=0
ignore_broadcast_ssid=0
wpa_passphrase=$AP_PASS
wpa_key_mgmt=WPA-PSK
wpa_pairwise=TKIP
rsn_pairwise=CCMP
EOF
HOSTAPD=$(command -v hostapd || echo /bin/hostapd)
"$HOSTAPD" -B "$ETC/hostapd.conf" 2>/dev/null
sleep 2
ifconfig wlan0 192.168.200.1 netmask 255.255.255.0 up
cat > "$ETC/udhcpd.conf" <<EOF
start 192.168.200.100
end 192.168.200.120
interface wlan0
option subnet 255.255.255.0
opt router 192.168.200.1
opt dns 192.168.200.1
option lease 86400
lease_file $ETC/udhcpd.lease
EOF
: > "$ETC/udhcpd.lease"
"$BB" udhcpd -S "$ETC/udhcpd.conf" 2>/dev/null &
"$BB" dnsd -i 192.168.200.1 -d -c /dev/null 2>/dev/null &
killall httpd 2>/dev/null
"$BB" httpd -p 80 -h "$HK/www" -c "$CFG/httpd.conf" 2>/dev/null
"$BB" httpd -p 8080 -h "$HK/www" -c "$CFG/httpd.conf" 2>/dev/null
echo "fallback AP '$AP_SSID' up on 192.168.200.1"
