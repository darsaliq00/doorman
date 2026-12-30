#!/bin/sh
# Doorman router setup, run by the Doorman app over SSH.
#   sh router-setup.sh check                 is this router ready? (prints @@ lines)
#   sh router-setup.sh install PKGFILE       install Doorman from the uploaded package
#   sh router-setup.sh tailscale             install Tailscale (for use away from home)
# Lines starting with @@ are for the app:
#   @@step NAME   @@info KEY=VALUE   @@fail MESSAGE   @@done
# Everything else is the package manager's own output, shown as details.

step() { echo "@@step $1"; }
info() { echo "@@info $1"; }
fail() { echo "@@fail $1"; exit 1; }

if command -v apk >/dev/null 2>&1; then MGR=apk; EXT=apk; else MGR=opkg; EXT=ipk; fi
have() { if [ $MGR = apk ]; then apk info -e "$1" >/dev/null 2>&1; else opkg list-installed "$1" 2>/dev/null | grep -q .; fi; }
# Some firmware runs from RAM (an initramfs; some switches do): the root is a
# tmpfs, and at best /etc, /usr and a few other folders are kept.
ram_root() { grep -q '^[^ ]* / tmpfs ' /proc/mounts; }
kept() { for d in /etc /usr /lib; do grep -q "^[^ ]* $d overlay " /proc/mounts || return 1; done; }
free_kb() { if ram_root && kept; then d=/usr; else d=/overlay; fi; df -k $d 2>/dev/null | awk 'NR==2 {print $4}'; }
ts_room() { free=$(free_kb); [ -z "$free" ] || [ "$free" -ge 12000 ]; }   # Tailscale needs about 12 MB
online() {
	for h in downloads.openwrt.org github.com; do
		nslookup "$h" >/dev/null 2>&1 && return 0
	done
	return 1
}
refresh() {
	step update
	if [ $MGR = apk ]; then apk update; else opkg update; fi
}
# What Doorman needs and this firmware doesn't have (normally nothing).
missing() {
	m=""
	for p in ucode ucode-mod-fs ucode-mod-uci uhttpd firewall4; do have $p || m="$m $p"; done
	echo $m
}

case "$1" in
check)
	[ -f /etc/openwrt_release ] || fail "This isn't an OpenWrt router."
	. /etc/openwrt_release
	info "release=$DISTRIB_RELEASE"
	info "arch=$DISTRIB_ARCH"
	info "model=$(cat /tmp/sysinfo/model 2>/dev/null)"
	info "manager=$MGR"
	info "ext=$EXT"
	info "free_kb=$(free_kb)"
	info "online=$(online && echo 1 || echo 0)"
	info "missing=$(missing)"
	if have doorman; then
		info "doorman=$(cat /usr/share/doorman/version 2>/dev/null || echo old)"
	else
		info "doorman="
	fi
	if command -v tailscale >/dev/null 2>&1; then info "tailscale=1"; else info "tailscale=0"; fi
	info "tailscale_fits=$(ts_room && echo 1 || echo 0)"
	echo "@@done"
	;;
install)
	f="$2"
	[ -s "$f" ] || fail "The package didn't arrive on the router."
	ram=
	if [ $MGR = apk ] && ram_root; then
		kept || fail "This firmware runs from memory and keeps nothing after a restart. Flash the full OpenWrt image first, then install Doorman."
		ram=--force-non-repository   # apk thinks the package would be lost
	fi
	free=$(free_kb)
	[ -n "$free" ] && [ "$free" -lt 1024 ] && fail "Not enough space on the router: ${free} KB free, needs about 1 MB."
	# Everything Doorman needs is normally in the firmware, so it installs
	# without internet. The optional packages follow when there is some
	# (/usr/share/doorman/extras.sh).
	need="$(missing)"
	net=--no-network   # don't wait for package feeds that aren't needed
	if [ -n "$need" ]; then
		online || fail "This router's firmware lacks $need. Connect the router to the internet once, then try again."
		refresh || fail "Couldn't download the package lists. Check the router's internet."
		net=
	fi
	step install
	if [ $MGR = apk ]; then
		# After a firmware upgrade such a router can still have the old package
		# list (/etc/apk/world). apk then refuses, or removes what isn't on it.
		if [ -n "$ram" ]; then
			sim="$(apk add $net --simulate --allow-untrusted $ram "$f" 2>&1)" && ! echo "$sim" | grep -q Purging || {
				echo "$sim"
				fail "Not installed: the package list on this device (/etc/apk/world) doesn't match its firmware (see details)."
			}
		fi
		apk add $net --allow-untrusted $ram "$f" || fail "Installing Doorman failed (see details)."
	else
		opkg install "$f" || fail "Installing Doorman failed (see details)."
	fi
	rm -f "$f"
	step start
	/etc/init.d/doorman enable >/dev/null 2>&1
	/etc/init.d/doorman restart >/dev/null 2>&1
	/etc/init.d/uhttpd reload >/dev/null 2>&1
	sleep 2
	echo "@@done"
	;;
tailscale)
	have tailscale && { echo "@@done"; exit 0; }
	ts_room || fail "Tailscale needs about 12 MB; the router has ${free} KB free. Doorman still works at home."
	refresh || fail "Couldn't download the package lists. Check the router's internet."
	step install
	if [ $MGR = apk ]; then apk add tailscale; else opkg install tailscale; fi || fail "Installing Tailscale failed (see details)."
	/etc/init.d/tailscale enable >/dev/null 2>&1
	/etc/init.d/tailscale start >/dev/null 2>&1
	sleep 3
	echo "@@done"
	;;
*)
	fail "usage: router-setup.sh check | install PKGFILE | tailscale"
	;;
esac
