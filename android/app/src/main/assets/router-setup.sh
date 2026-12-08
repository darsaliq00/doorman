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
free_kb() { df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}'; }
online() {
	for h in downloads.openwrt.org github.com; do
		nslookup "$h" >/dev/null 2>&1 && return 0
	done
	return 1
}
refresh() {
	step update
	if [ $MGR = apk ]; then apk update; else opkg update; fi || fail "Couldn't download the package lists. Check the router's internet."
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
	if have doorman; then
		info "doorman=$(cat /usr/share/doorman/version 2>/dev/null || echo old)"
	else
		info "doorman="
	fi
	if command -v tailscale >/dev/null 2>&1; then info "tailscale=1"; else info "tailscale=0"; fi
	echo "@@done"
	;;
install)
	f="$2"
	[ -s "$f" ] || fail "The package didn't arrive on the router."
	free=$(free_kb)
	[ -n "$free" ] && [ "$free" -lt 1024 ] && fail "Not enough space on the router: ${free} KB free, needs about 1 MB."
	online || fail "The router has no internet. It needs it once to download what Doorman uses."
	refresh
	step install
	if [ $MGR = apk ]; then
		apk add --allow-untrusted "$f" || fail "Installing Doorman failed (see details)."
	else
		opkg install "$f" || fail "Installing Doorman failed (see details)."
	fi
	rm -f "$f"
	# Bridge filtering (holding new devices on WiFi/LAN): best effort, since
	# snapshot firmware often can't install kernel modules.
	if ! nft add table bridge doorman_probe >/dev/null 2>&1; then
		if [ $MGR = apk ]; then apk add kmod-nft-bridge >/dev/null 2>&1; else opkg install kmod-nft-bridge >/dev/null 2>&1; fi
		nft add table bridge doorman_probe >/dev/null 2>&1 || echo "Note: kmod-nft-bridge isn't available for this firmware, so new devices are cut off from the internet but can still reach other devices on the LAN."
	fi
	nft delete table bridge doorman_probe >/dev/null 2>&1
	step start
	/etc/init.d/doorman enable >/dev/null 2>&1
	/etc/init.d/doorman restart >/dev/null 2>&1
	/etc/init.d/uhttpd reload >/dev/null 2>&1
	sleep 2
	echo "@@done"
	;;
tailscale)
	have tailscale && { echo "@@done"; exit 0; }
	free=$(free_kb)
	[ -n "$free" ] && [ "$free" -lt 12000 ] && fail "Tailscale needs about 12 MB; the router has ${free} KB free. Doorman still works at home."
	refresh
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
