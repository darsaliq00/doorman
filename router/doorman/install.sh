#!/bin/sh
# Installs (or updates) Doorman on an OpenWrt router from this folder:
#   sh install.sh
# Checks the router first (doorman doctor) and stops if something needed is
# missing. Safe to run again: keeps the device list and the API token.
# Protection (holding new devices) starts OFF; turn on with: doorman enforce on
# Remove with: sh /usr/share/doorman/uninstall.sh
set -e
cd "$(dirname "$0")"

if ! command -v ucode >/dev/null 2>&1; then
	echo "This router has no ucode. Doorman needs OpenWrt 22.03 or newer."
	exit 1
fi

# --- Check the router first -------------------------------------------------
lib=/tmp/doorman-check
rm -rf $lib && mkdir -p $lib/doorman && cp doctor.uc $lib/doorman/
if ! ucode -L "$lib/*.uc" -e 'exit(require("doorman.doctor").main([]) ? 0 : 1)'; then
	rm -rf $lib
	echo "Fix the problems marked with a cross, then run install.sh again."
	exit 1
fi
rm -rf $lib

# --- Copy the files ------------------------------------------------------------
put() { cp "$1" "$3" && chmod "$2" "$3"; }

mkdir -p /usr/share/ucode/doorman /www-doorman/cgi-bin /www-doorman-portal/cgi-bin /www-doorman-ask/cgi-bin /usr/share/doorman
for m in core devices wifi lan system diag health doctor bloat users audit alerts terminal adguard rgb pkgs limits game wifidoc sched ifaces mode networks uplink report usb internet vpn history sites screen failover portal mesh netmap web traffic remote outages online family block weekly ddns ports; do
	put "$m.uc" 0644 "/usr/share/ucode/doorman/$m.uc"
done
put doorman 0755 /usr/bin/doorman
put doorman.init 0755 /etc/init.d/doorman
put api 0755 /www-doorman/cgi-bin/api
put portal.cgi 0755 /www-doorman-portal/cgi-bin/portal
put ask.cgi 0755 /www-doorman-ask/cgi-bin/ask
put 90-doorman.hotplug 0644 /etc/hotplug.d/iface/90-doorman
put setup.sh 0755 /usr/share/doorman/setup.sh
put extras.sh 0755 /usr/share/doorman/extras.sh
put mesh.sh 0755 /usr/share/doorman/mesh.sh
put ts-zone.sh 0755 /usr/share/doorman/ts-zone.sh
put uninstall.sh 0755 /usr/share/doorman/uninstall.sh
put web.sh 0755 /usr/share/doorman/web.sh

# The web app (http://doorman.lan), when this folder has it: a www/ folder
# beside this script, copied from www/ in the doorman-console repository.
if [ -f www/index.html ]; then
	rm -rf /www/doorman && mkdir -p /www/doorman && cp -r www/. /www/doorman/
fi

sh /usr/share/doorman/setup.sh
