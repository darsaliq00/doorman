#!/bin/sh
# Doorman: one firewall zone for Tailscale (tailscale0), and Doorman's rules
# that let the app (8099), LuCI (80) and the terminal (7682) in from it.
#
# If the router already has a zone for tailscale0 (made by hand or by another
# package, often without a section name), that zone is used and Doorman's own
# "tailscale" zone is removed: two zones for the same device make fw4 refuse
# to load ("redefinition of symbol 'tailscale_devices'"), which cuts every
# LAN device off the internet on the next firewall reload.
#
# Prints the zone name used. Changes are committed, not reloaded.

ours=tailscale
other=""
for sec in $(uci -q -X show firewall | sed -n "s/^firewall\.\([^.=]*\)=zone$/\1/p"); do
	[ "$sec" = "$ours" ] && continue
	n="$(uci -q get firewall.$sec.name)"
	d=" $(uci -q get firewall.$sec.device) "
	net=" $(uci -q get firewall.$sec.network) "
	case "$d$net" in
	*" tailscale0 "*|*" tailscale "*) other="$sec"; break ;;
	esac
	[ "$n" = "tailscale" ] && { other="$sec"; break; }
done

if [ -n "$other" ]; then
	uci -q delete firewall.$ours
	zone="$(uci -q get firewall.$other.name)"
	[ -n "$zone" ] || { zone=tailscale; uci set firewall.$other.name=tailscale; }
	# The device must be in the zone for the rules below to match.
	case " $(uci -q get firewall.$other.device) " in
	*" tailscale0 "*) ;;
	*) case " $(uci -q get firewall.$other.network) " in
	   *" tailscale "*) [ -n "$(uci -q get network.tailscale)" ] || uci add_list firewall.$other.device='tailscale0' ;;
	   *) uci add_list firewall.$other.device='tailscale0' ;;
	   esac ;;
	esac
else
	zone=tailscale
	if [ -z "$(uci -q get firewall.$ours)" ]; then
		uci set firewall.$ours=zone
		uci set firewall.$ours.name='tailscale'
		uci add_list firewall.$ours.device='tailscale0'
		uci set firewall.$ours.input='REJECT'
		uci set firewall.$ours.output='ACCEPT'
		uci set firewall.$ours.forward='REJECT'
	fi
fi

for rule in "doorman_api:8099:Allow-Doorman-API" "luci_ts:80:Allow-LuCI-Tailscale" "doorman_term:7682:Allow-Doorman-Terminal"; do
	id="${rule%%:*}"; rest="${rule#*:}"; port="${rest%%:*}"; name="${rest#*:}"
	if [ -z "$(uci -q get firewall.$id)" ]; then
		uci set firewall.$id=rule
		uci set firewall.$id.name="$name"
		uci set firewall.$id.proto='tcp'
		uci set firewall.$id.dest_port="$port"
		uci set firewall.$id.target='ACCEPT'
	fi
	uci set firewall.$id.src="$zone"
done
uci -q delete firewall.devguard_api
uci commit firewall
echo "$zone"
