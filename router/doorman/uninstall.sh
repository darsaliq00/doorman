#!/bin/sh
# Doorman uninstall: removes the rules, the API web server and the firewall
# rule. Every device gets normal internet again.
#   sh /usr/share/doorman/uninstall.sh           manual install: also deletes files
#   sh /usr/share/doorman/uninstall.sh --package  package prerm: the package manager deletes files
#   add --purge to also delete the device list and token (/etc/config/doorman)

PKG=0; PURGE=0
for a in "$@"; do
	[ "$a" = "--package" ] && PKG=1
	[ "$a" = "--purge" ] && PURGE=1
done

for p in $(ps w | grep "[d]oorman/rollback" | awk '{print $1}'); do kill $p 2>/dev/null; done
# Game mode off (puts the old SQM settings back) and no more schedules.
[ -f /etc/doorman/game.state ] && ucode -L /usr/share/ucode -e 'require("doorman.game").set(false)' >/dev/null 2>&1
nft delete table inet doorman_game 2>/dev/null
# dnsmasq stops logging for "top sites" (setup turns it on again after an
# update, if it was on).
[ -f /usr/share/ucode/doorman/sites.uc ] && ucode -L /usr/share/ucode -e 'require("doorman.sites").wire(false)' >/dev/null 2>&1
nft delete table inet doorman_portal 2>/dev/null
for r in default 0.0.0.0/1 128.0.0.0/1; do while ip route del $r metric 5 2>/dev/null; do :; done; done
# VPN profiles are kept with the device list, and go with it.
[ $PURGE = 1 ] && [ -f /usr/share/ucode/doorman/vpn.uc ] && ucode -L /usr/share/ucode -e 'require("doorman.vpn").purge()' >/dev/null 2>&1
rm -f /usr/lib/sqm/doorman_game.qos /etc/doorman/game.state /etc/doorman/extras-pending
if grep -q '# doorman schedules: begin' /etc/crontabs/root 2>/dev/null; then
	sed -i '/# doorman schedules: begin/,/# doorman schedules: end/d' /etc/crontabs/root
	/etc/init.d/cron restart >/dev/null 2>&1
fi
[ -f /usr/share/doorman/web.sh ] && sh /usr/share/doorman/web.sh off
/etc/init.d/doorman stop 2>/dev/null
/etc/init.d/doorman disable 2>/dev/null
nft delete table inet doorman 2>/dev/null
nft delete table bridge doorman 2>/dev/null
for p in $(ps w | grep "[/]tmp/doorman/block-" | awk '{print $1}'); do kill $p 2>/dev/null; done
rm -rf /tmp/doorman
rm -f /etc/hotplug.d/dhcp/90-doorman

uci -q delete uhttpd.doorman; uci -q delete uhttpd.doorman_portal; uci -q delete uhttpd.doorman_ask; uci commit uhttpd
uci -q delete firewall.doorman_api; uci -q delete firewall.doorman_term; uci -q delete firewall.doorman_agh; uci -q delete firewall.doorman_portal
for s in $(uci -q show firewall | sed -n 's/^firewall\.\(doorman_relay_[a-z0-9_]*\)=.*/\1/p'); do uci -q delete firewall.$s; done
uci commit firewall
sed -i '/doorman/d' /etc/sysupgrade.conf
# Only on firmware that runs from RAM (see setup.sh).
[ -f /etc/rc.local ] && sed -i '/doorman\/setup.sh --boot/d' /etc/rc.local
rm -rf /usr/share/doorman/www

if [ $PKG = 0 ]; then
	rm -rf /usr/share/ucode/doorman /usr/bin/doorman /etc/init.d/doorman /www-doorman /www-doorman-portal /www-doorman-ask \
		/etc/hotplug.d/iface/90-doorman /usr/share/doorman /www/doorman
fi
[ $PURGE = 1 ] && rm -f /etc/config/doorman

/etc/init.d/uhttpd reload
/etc/init.d/firewall reload >/dev/null 2>&1
echo "Doorman removed.$( [ $PURGE = 0 ] && [ -f /etc/config/doorman ] && echo ' Device list kept in /etc/config/doorman (add --purge to delete it).')"
exit 0
