#!/bin/sh
# Doorman in the browser: http://doorman.lan opens the Doorman web app, while
# the router's own address and openwrt.lan still open LuCI as before.
#   sh web.sh on        set it up (run by setup when the web app is installed)
#   sh web.sh off       take it away again (run by uninstall)
#   sh web.sh refresh   follow a new LAN address (run by the hotplug script)
#
# How: the web app's files are in /www/doorman/ on the main web server (the
# one LuCI uses, port 80), the API is linked in as /cgi-bin/doorman, and a
# small start page (doorman.html, served before LuCI's index.html) sends
# browsers that asked for doorman.* to the web app and the rest to LuCI.
# dnsmasq answers "doorman" (doorman.lan) with the router's LAN address.

APP=/www/doorman
START=/www/doorman.html
LINK=/www/cgi-bin/doorman

lan_ip() { uci -q get network.lan.ipaddr | cut -d/ -f1; }

start_page() {
	if [ -e /www/cgi-bin/luci ]; then
		other=/cgi-bin/luci/
	else
		other=/doorman/
	fi
	cat > "$START.tmp" <<EOF
<!doctype html>
<meta charset="utf-8">
<title>Router</title>
<script>location.replace(/^doorman(\.|$)/i.test(location.hostname) ? '/doorman/' : '$other');</script>
<noscript><a href="/doorman/">Doorman</a> &nbsp; <a href="/cgi-bin/luci/">LuCI</a></noscript>
EOF
	mv "$START.tmp" "$START"
}

set_name() {
	ip="$(lan_ip)"
	[ -n "$ip" ] || return 1
	[ "$(uci -q get dhcp.doorman_web.ip)" = "$ip" ] && return 1
	uci -q get dhcp.doorman_web >/dev/null || uci set dhcp.doorman_web=domain
	uci set dhcp.doorman_web.name=doorman
	uci set dhcp.doorman_web.ip="$ip"
	uci commit dhcp
	return 0
}

case "$1" in
on)
	[ -d "$APP" ] || { echo "The Doorman web app is not installed."; exit 1; }
	if [ "$(uci -q get uhttpd.main)" != uhttpd ]; then
		echo "This router's web pages are not served by uhttpd, so doorman.lan is not set up."
		echo "The web app is still at http://<router>/doorman/ if the web server serves /www."
		exit 0
	fi
	ln -sf /www-doorman/cgi-bin/api "$LINK"
	start_page
	# doorman.html first, then the names uhttpd already used (its defaults
	# when none were set), so every other folder keeps its index.html.
	if ! uci -q get uhttpd.main.index_page | grep -qw doorman.html; then
		old="$(uci -q get uhttpd.main.index_page)"
		uci -q delete uhttpd.main.index_page
		uci add_list uhttpd.main.index_page=doorman.html
		for p in ${old:-index.html index.htm default.html default.htm}; do
			uci add_list uhttpd.main.index_page="$p"
		done
		uci commit uhttpd
	fi
	set_name && /etc/init.d/dnsmasq reload >/dev/null 2>&1
	/etc/init.d/uhttpd reload
	echo "Doorman web app: http://doorman.lan"
	;;
off)
	rm -f "$LINK" "$START"
	if uci -q get uhttpd.main.index_page | grep -qw doorman.html; then
		uci -q del_list uhttpd.main.index_page=doorman.html
		uci commit uhttpd
		/etc/init.d/uhttpd reload
	fi
	if uci -q get dhcp.doorman_web >/dev/null; then
		uci -q delete dhcp.doorman_web
		uci commit dhcp
		/etc/init.d/dnsmasq reload >/dev/null 2>&1
	fi
	# The tailnet HTTPS address (remote.uc), when it was turned on.
	if command -v tailscale >/dev/null 2>&1 &&
		tailscale serve status --json 2>/dev/null | grep -q '127.0.0.1:80/doorman/'; then
		for p in /doorman/ /cgi-bin/doorman /; do
			tailscale serve --https=443 --set-path="$p" off >/dev/null 2>&1
		done
	fi
	rm -rf /tmp/doorman/web
	;;
refresh)
	[ -L "$LINK" ] || exit 0
	set_name && /etc/init.d/dnsmasq reload >/dev/null 2>&1
	;;
*)
	echo "usage: web.sh on|off|refresh"
	exit 1
	;;
esac
exit 0
