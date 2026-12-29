#!/bin/sh
# Installs the optional packages Doorman can use but doesn't need:
#   kmod-nft-bridge  keeps held devices away from other devices at home
#   ucode-mod-socket ask TVs, speakers and printers for their names (once, not
#                    on small routers)
#   nlbwmon          counts data per device (once, not on small routers; if
#                    it's removed later, it stays removed)
# Doorman itself installs without internet, so these wait until the router
# is online: the watcher runs "extras.sh --if-pending" every few minutes.

PEND=/etc/doorman/extras-pending
LOCK=/tmp/doorman-extras.lock
[ "$1" = --if-pending ] && [ ! -e $PEND ] && exit 0
mkdir $LOCK 2>/dev/null || exit 0
trap 'rmdir $LOCK' EXIT
mkdir -p /etc/doorman

# A switch only passes traffic on: neither package has anything to do there.
if doorman info 2>/dev/null | grep -q '"mode": "switch"'; then rm -f $PEND; exit 0; fi

if [ -x /usr/bin/apk ]; then UPDATE="apk --wait 60 update"; ADD="apk --wait 60 add"
else UPDATE="opkg update"; ADD="opkg install"; fi

bridge() {
	nft add table bridge doorman_probe 2>/dev/null || return 1
	nft delete table bridge doorman_probe 2>/dev/null
}

small=0
doorman doctor --json 2>/dev/null | grep -q '"on": true' && small=1
nlbw=0
[ $small = 0 ] && [ "$(uci -q get doorman.main.nlbw_auto)" != 1 ] && [ ! -x /usr/sbin/nlbw ] && nlbw=1
had=0
bridge && had=1
sock=0
[ $small = 0 ] && [ "$(uci -q get doorman.main.socket_auto)" != 1 ] && [ ! -e /usr/lib/ucode/socket.so ] && sock=1

if [ $had = 0 ] || [ $nlbw = 1 ] || [ $sock = 1 ]; then
	if ! nslookup downloads.openwrt.org >/dev/null 2>&1; then
		[ -e $PEND ] || touch $PEND
		exit 0
	fi
	# One dead feed (common on custom firmware) is no reason to stop.
	$UPDATE
fi

# Asked for by name: the package only wants it optionally (snapshot firmware
# may lack it), so apk would otherwise drop it as unneeded on updates.
$ADD kmod-nft-bridge
[ $had = 0 ] && bridge && doorman apply

[ $sock = 1 ] && $ADD ucode-mod-socket

if [ $nlbw = 1 ] && $ADD nlbwmon; then
	/etc/init.d/nlbwmon enable
	/etc/init.d/nlbwmon start
fi

# Downloads can also fail while there is internet: without a clock battery the
# date is wrong until NTP has set it, and then no certificate is valid. A few
# more tries, not forever: some firmware has no kmod-nft-bridge at all.
if ! bridge || { [ $nlbw = 1 ] && [ ! -x /usr/sbin/nlbw ]; } || { [ $sock = 1 ] && [ ! -e /usr/lib/ucode/socket.so ]; }; then
	n=$(cat $PEND 2>/dev/null)
	if [ "${n:-0}" -lt 5 ]; then
		echo $((${n:-0} + 1)) > $PEND
		exit 0
	fi
fi
if [ $small = 0 ] && [ "$(uci -q get doorman.main.nlbw_auto)" != 1 ]; then
	uci set doorman.main.nlbw_auto=1
	uci commit doorman
fi
if [ $small = 0 ] && [ "$(uci -q get doorman.main.socket_auto)" != 1 ]; then
	uci set doorman.main.socket_auto=1
	uci commit doorman
fi
rm -f $PEND
exit 0
