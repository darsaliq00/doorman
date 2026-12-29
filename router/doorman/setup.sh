#!/bin/sh
# Doorman setup: config, API web server, firewall, service.
# Run by install.sh (manual install) and by the package's postinst.
#   sh setup.sh            manual install (also keeps files across sysupgrade)
#   sh setup.sh --package  installed as an apk/opkg package
#   sh setup.sh --boot     from /etc/rc.local where the system runs from RAM
# Safe to run again: keeps the device list and the API token.

# Some firmware runs from RAM (an initramfs) and keeps only /etc, /usr and a few
# other folders: some switches do. The web folders are gone there after a
# restart, and the boot list was read before /etc held Doorman's service. So a
# copy waits in /usr, and rc.local puts it back and starts what is missing.
KEEP=/usr/share/doorman/www
BOOT='[ -f /usr/share/doorman/setup.sh ] && sh /usr/share/doorman/setup.sh --boot'
if [ "$1" = "--boot" ]; then
	[ -d $KEEP ] || exit 0
	new=0
	for d in www-doorman www-doorman-portal www-doorman-ask; do
		[ -d $KEEP/$d ] && [ ! -d /$d ] && cp -r $KEEP/$d /$d && new=1
	done
	/etc/init.d/doorman running || /etc/init.d/doorman start
	[ $new = 1 ] && /etc/init.d/uhttpd restart
	exit 0
fi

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

# --- Firmware that runs from RAM (see the top) -----------------------------
if [ "$(awk '$2 == "/" { t = $3 } END { print t }' /proc/mounts)" = tmpfs ]; then
	rm -rf $KEEP
	mkdir -p $KEEP
	for d in www-doorman www-doorman-portal www-doorman-ask; do [ -d /$d ] && cp -r /$d $KEEP/; done
	[ -f /etc/rc.local ] || printf 'exit 0\n' > /etc/rc.local
	if ! grep -qF "$BOOT" /etc/rc.local; then
		{ printf '%s\n' "$BOOT"; cat /etc/rc.local; } > /etc/rc.local.new
		cat /etc/rc.local.new > /etc/rc.local
		rm -f /etc/rc.local.new
	fi
fi

# --- Web app at http://doorman.lan (when its files are installed) -----------
[ -d /www/doorman ] && sh /usr/share/doorman/web.sh on

# --- What devices say about themselves (hints.sh), to tell what they are ----
# dnsmasq only runs scripts when there was one at its start. Not on small
# routers: it costs a few processes for every address given out.
if [ $small = 0 ]; then
	mkdir -p /etc/hotplug.d/dhcp
	cp /usr/share/doorman/hints.sh /etc/hotplug.d/dhcp/90-doorman && chmod 644 /etc/hotplug.d/dhcp/90-doorman
	if pidof dnsmasq >/dev/null && [ -x /usr/lib/dnsmasq/dhcp-script.sh ] && ! grep -qs '^dhcp-script=' /var/etc/dnsmasq.conf*; then
		/etc/init.d/dnsmasq restart >/dev/null 2>&1
	fi
else
	rm -f /etc/hotplug.d/dhcp/90-doorman
fi

# --- Tailscale zone: only the API and LuCI are reachable from the tailnet --
# Reuses a zone the router already has for tailscale0 (see ts-zone.sh).
sh /usr/share/doorman/ts-zone.sh >/dev/null

# --- Keep across firmware upgrades (manual installs only; a package keeps
# its config file by itself and is reinstalled with the firmware) ---------
if [ $PKG = 0 ]; then
	for f in /usr/share/ucode/doorman/ /usr/bin/doorman /etc/init.d/doorman \
		/www-doorman/ /www-doorman-portal/ /www-doorman-ask/ /etc/hotplug.d/iface/90-doorman /etc/hotplug.d/dhcp/90-doorman /usr/share/doorman/ /etc/config/doorman \
		/www/doorman/ /www/doorman.html /www/cgi-bin/doorman; do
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
# The guest login page's web server and firewall rule, if it is on.
doorman restore-extras
/etc/init.d/doorman enable
/etc/init.d/doorman start
/etc/init.d/uhttpd reload
/etc/init.d/firewall reload >/dev/null 2>&1

echo
echo "Doorman installed. Protection is $( [ "$(uci -q get doorman.main.enforce)" = 1 ] && echo ON || echo OFF )."
[ $small = 1 ] && echo "Small-router mode is ON (see: doorman doctor)."
echo "Connect the app with:  doorman pair"
# Once the services have settled and the package manager is free again: the
# optional packages (when there is internet, see extras.sh), then check that
# devices still get online and repair what can be repaired.
(sleep 30
 sh /usr/share/doorman/extras.sh
 /usr/bin/doorman selfcheck --fix) >/dev/null 2>&1 </dev/null &
exit 0
