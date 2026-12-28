#!/bin/sh
# What a device says about itself when it asks for an address: the options it
# wants (55), its vendor and user class (60, 77), its name and its MUD link.
# The apps work out from it what kind of device it is. setup.sh puts this in
# /etc/hotplug.d/dhcp/; it runs only when an address is given out, and keeps
# one small file per device in RAM.
[ "$ACTION" = add ] || [ "$ACTION" = update ] || exit 0
[ -n "$DNSMASQ_REQUESTED_OPTIONS$DNSMASQ_VENDOR_CLASS$DNSMASQ_MUD_URL" ] || exit 0

mac=$(printf %s "$MACADDR" | tr A-F a-f)
case "$mac" in
	*[!0-9a-f:]*) exit 0 ;;
	??:??:??:??:??:??) ;;
	*) exit 0 ;;
esac

dir=/tmp/doorman/hints
mkdir -p "$dir"
# Anything on the network can make up addresses: never more than 300 files.
if [ ! -f "$dir/$mac" ] && [ "$(ls "$dir" | wc -l)" -ge 300 ]; then
	ls -t "$dir" | tail -n 50 | while read -r old; do rm -f "$dir/$old"; done
fi

# Printable text only, on one line, and not too long.
clean() { printf %s "$1" | tr -cd ' -~' | cut -c1-"$2"; }
{
	echo "opts=$(printf %s "$DNSMASQ_REQUESTED_OPTIONS" | tr -cd '0-9,' | cut -c1-200)"
	echo "class=$(clean "$DNSMASQ_VENDOR_CLASS" 120)"
	echo "user=$(clean "$DNSMASQ_USER_CLASS0" 60)"
	echo "host=$(clean "$DNSMASQ_SUPPLIED_HOSTNAME" 64)"
	echo "mud=$(clean "$DNSMASQ_MUD_URL" 200)"
} > "$dir/.$mac.tmp" && mv "$dir/.$mac.tmp" "$dir/$mac"
exit 0
