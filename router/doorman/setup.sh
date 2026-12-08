#!/bin/sh
# Doorman setup: config, API web server, firewall, service.
# Run by install.sh (manual install) and by the package's postinst.
#   sh setup.sh            manual install (also keeps files across sysupgrade)
#   sh setup.sh --package  installed as an apk/opkg package
# Safe to run again: keeps the device list and the API token.

PKG=0
[ "$1" = "--package" ] && PKG=1

# --- Config ---------------------------------------------------------------
[ -f /etc/config/doorman ] || touch /etc/config/doorman

# Move over an older Device Guard install (same device list and token).
if [ -f /etc/config/devguard ] && [ -z "$(uci -q get doorman.main)" ]; then
	echo "Moving Device Guard settings to Doorman"
	sed 's/^config devguard /config doorman /' /etc/config/devguard > /etc/config/doorman
	/etc/init.d/devguard stop 2>/dev/null || true
	/etc/init.d/devguard disable 2>/dev/null || true
fi

if [ -z "$(uci -q get doorman.main.token)" ]; then
	uci set doorman.main=doorman
	uci set doorman.main.enforce=0
	uci set doorman.main.token="$(head -c 24 /dev/urandom | hexdump -v -e '1/1 "%02x"')"
fi
lan_dev="$(uci -q get network.lan.device || echo br-lan)"
uci set doorman.main.lan_device="$lan_dev"
uci commit doorman

# Small-router mode (little RAM or flash) also limits the API web server.
small=0
doorman doctor --json 2>/dev/null | grep -q '"on": true' && small=1

# --- API web server on port 8099 -------------------------------------------
if [ -z "$(uci -q get uhttpd.doorman)" ]; then
	uci set uhttpd.doorman=uhttpd
	uci add_list uhttpd.doorman.listen_http='0.0.0.0:8099'
	uci set uhttpd.doorman.home='/www-doorman'
	uci set uhttpd.doorman.cgi_prefix='/cgi-bin'
	uci set uhttpd.doorman.script_timeout='60'
	uci set uhttpd.doorman.rfc1918_filter='0'
fi
uci set uhttpd.doorman.max_requests="$([ $small = 1 ] && echo 4 || echo 12)"
uci -q delete uhttpd.devguard
uci commit uhttpd

# --- Tailscale zone: only the API and LuCI are reachable from the tailnet --
if [ -z "$(uci -q get firewall.tailscale)" ]; then
	uci set firewall.tailscale=zone
	uci set firewall.tailscale.name='tailscale'
	uci add_list firewall.tailscale.device='tailscale0'
	uci set firewall.tailscale.input='REJECT'
	uci set firewall.tailscale.output='ACCEPT'
	uci set firewall.tailscale.forward='REJECT'
fi
for rule in "doorman_api:8099:Allow-Doorman-API" "luci_ts:80:Allow-LuCI-Tailscale" "doorman_term:7682:Allow-Doorman-Terminal"; do
	id="${rule%%:*}"; rest="${rule#*:}"; port="${rest%%:*}"; name="${rest#*:}"
	if [ -z "$(uci -q get firewall.$id)" ]; then
		uci set firewall.$id=rule
		uci set firewall.$id.name="$name"
		uci set firewall.$id.src='tailscale'
		uci set firewall.$id.proto='tcp'
		uci set firewall.$id.dest_port="$port"
		uci set firewall.$id.target='ACCEPT'
	fi
done
uci -q delete firewall.devguard_api
uci commit firewall

# --- Keep across firmware upgrades (manual installs only; a package keeps
# its config file by itself and is reinstalled with the firmware) ---------
if [ $PKG = 0 ]; then
	for f in /usr/share/ucode/doorman/ /usr/bin/doorman /etc/init.d/doorman \
		/www-doorman/ /etc/hotplug.d/iface/90-doorman /usr/share/doorman/ /etc/config/doorman; do
		grep -qx "$f" /etc/sysupgrade.conf || echo "$f" >> /etc/sysupgrade.conf
	done
fi
# The activity log, its undo copies and the planned-restart marker, for both
# kinds of install.
mkdir -p /etc/doorman
grep -qx /etc/doorman/ /etc/sysupgrade.conf || echo /etc/doorman/ >> /etc/sysupgrade.conf

# Remove the old Device Guard files (their job is done by Doorman now).
rm -f /usr/bin/devguard /usr/share/ucode/devguard.uc /etc/init.d/devguard
rm -rf /www-devguard
nft delete table inet devguard 2>/dev/null
nft delete table bridge devguard 2>/dev/null

/etc/init.d/doorman stop 2>/dev/null
doorman import
/etc/init.d/doorman enable
/etc/init.d/doorman start
/etc/init.d/uhttpd reload
/etc/init.d/firewall reload >/dev/null 2>&1

echo
echo "Doorman installed. Protection is $( [ "$(uci -q get doorman.main.enforce)" = 1 ] && echo ON || echo OFF )."
[ $small = 1 ] && echo "Small-router mode is ON (see: doorman doctor)."
echo "Connect the app with:  doorman pair"
# After an update, check devices still get online (DNS, firewall, rules) once
# the services have settled, and repair what can be repaired.
# kmod-nft-bridge is optional in the package (snapshot firmware may lack it),
# so apk would drop it as unneeded on updates: ask for it by name once the
# package manager is free again. Then check devices still get online.
(sleep 30
 if [ -x /usr/bin/apk ]; then apk add kmod-nft-bridge; else opkg install kmod-nft-bridge; fi
 /usr/bin/doorman selfcheck --fix) >/dev/null 2>&1 </dev/null &
exit 0
