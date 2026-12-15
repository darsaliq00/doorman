#!/bin/sh
# Doorman mesh: joins a second OpenWrt router to this one over encrypted
# 802.11s WiFi. The same script runs on both routers:
#
# main router (started by the Doorman API, see mesh.uc)
#   mesh.sh main-setup             mesh-capable WiFi package + mesh network
#   mesh.sh main-remove            take the mesh network away again
#   mesh.sh main-link              prepare a new router over a cable
#   mesh.sh link-problem           why main-link can't work here, if so
#
# second router (copied there by the app and run over SSH, see MeshActivity)
#   mesh.sh node-check MAIN_MAC [new]
#                                  is this router ready? changes nothing
#                                  (new: it may still have no password)
#   mesh.sh node-password < PASSWORD
#   mesh.sh node-ready IP          has node-address taken effect?
#   mesh.sh node-address IP MASK GATEWAY NOW
#                                  own address in the main network, no DHCP
#   mesh.sh node-setup NOW < PROFILE.json
#                                  mesh package, mesh link, the main WiFi names
#   mesh.sh node-join              waits until the cable is out, then bridges
#                                  the mesh to the LAN (never both: a loop)
#   mesh.sh node-status            how far node-join is
#   mesh.sh node-leave             puts the router's own settings back
#
# Lines starting with @@ are for the app, like in router-setup.sh:
#   @@step NAME   @@info KEY=VALUE   @@fail MESSAGE   @@done

SEC=dmmesh                       # our section in /etc/config/wireless
KEEP=/etc/doorman-mesh           # the second router's settings from before
RUN=/tmp/doorman-mesh            # joining progress, downloads
HOSTAP=/usr/share/hostap         # WiFi scripts that must fit the WiFi package

step() { echo "@@step $1"; }
info() { echo "@@info $1"; }
fail() { echo "@@fail $1"; exit 1; }
finish() { echo "@@done"; exit 0; }

if command -v apk >/dev/null 2>&1; then MGR=apk; else MGR=opkg; fi
installed() { if [ $MGR = apk ]; then apk info 2>/dev/null; else opkg list-installed 2>/dev/null | cut -d' ' -f1; fi; }
free_kb() { df -k /overlay 2>/dev/null | awk 'NR==2 {print $4}'; }
sections() { uci -q show wireless | sed -n "s/^wireless\.\(.*\)=$1\$/\1/p"; }   # TYPE

# --- WiFi facts ---------------------------------------------------------------

radio_band() {
	case "$(uci -q get "wireless.$1.band")$(uci -q get "wireless.$1.hwmode")" in
	5g*|11a*) echo 5g ;; 2g*|11g*|11b*) echo 2g ;; 6g*) echo 6g ;;
	esac
}
# The 5 GHz radio's section in /etc/config/wireless.
radio5() {
	for r in $(sections wifi-device); do
		[ "$(radio_band "$r")" = 5g ] && { echo "$r"; return; }
	done
}
# The hardware that does 5 GHz (channel 36) and mesh, e.g. phy1.
mesh_phy() {
	for p in /sys/class/ieee80211/*; do
		p="${p##*/}"
		facts="$(iw phy "$p" info 2>/dev/null)"
		echo "$facts" | grep -qE '(^|[^0-9])5180(\.0)? MHz' || continue
		echo "$facts" | grep -q '\* mesh point$' || continue
		echo "$p"; return
	done
}
mesh_if() { iw dev 2>/dev/null | awk '$1 == "Interface" {i=$2} $1 == "type" && $2 == "mesh" {print i; exit}'; }
aps_up() { ubus list 2>/dev/null | grep -c '^hostapd\.'; }
peer_up() {
	i="$(mesh_if)"; [ -n "$i" ] || return 1
	iw dev "$i" station dump 2>/dev/null | grep -q 'mesh plink:[[:space:]]*ESTAB'
}
# A width both routers can use: at most 80 MHz (wider needs a radar wait on
# channel 36) and no newer WiFi than this radio has.
fit_mode() {  # e.g. HE160
	g="$(echo "$1" | sed 's/[0-9].*//')"; w="${1#"$g"}"
	case "$w" in 20|40|80) ;; *) w=80 ;; esac
	facts="$(iw phy "$(mesh_phy)" info 2>/dev/null)"
	[ "$g" = EHT ] && ! echo "$facts" | grep -q 'EHT' && g=HE
	[ "$g" = HE ] && ! echo "$facts" | grep -q 'HE Iftypes' && g=VHT
	case "$g" in HT|VHT|HE|EHT) ;; *) g=VHT ;; esac
	[ "$g" = HT ] && [ "$w" = 80 ] && w=40
	echo "$g$w"
}

# --- The WiFi package ---------------------------------------------------------

mesh_ready() { command -v wpa_supplicant >/dev/null 2>&1 && wpa_supplicant -vmesh >/dev/null 2>&1; }

# The WiFi packages to replace: wpad-basic-mbedtls and its relatives.
old_wpad() {
	installed | grep -E '^(wpad|hostapd|wpa-supplicant)(-|$)' | grep -vE '^hostapd-(common|utils|radius-server)$'
}
new_wpad() {  # OLD
	case "$1" in
	*wolfssl*) echo wpad-mesh-wolfssl ;;
	*openssl*) echo wpad-mesh-openssl ;;
	wpad-basic|wpad-mini) echo wpad-mesh-wolfssl ;;     # 21.02 and older
	*) echo wpad-mesh-mbedtls ;;
	esac
}

unpack() {  # FILE DIR
	if [ $MGR = apk ]; then apk extract --allow-untrusted --destination "$2" "$1" >/dev/null 2>&1
	else tar -xzOf "$1" ./data.tar.gz 2>/dev/null | tar -xz -C "$2" 2>/dev/null; fi
}

# Snapshot firmware gets newer packages than it was built with. The WiFi
# package brings scripts that use functions of scripts already here; when one
# is missing, no WiFi starts at all. DIR has the files the new packages bring.
# Prints what is missing.
scripts_missing() {  # DIR
	n="$1/usr/share/hostap"
	[ -d "$n" ] || return 0
	c="$n/common.uc"; [ -f "$c" ] || c="$HOSTAP/common.uc"
	[ -f "$c" ] || return 0
	have="$(tr '\n' ' ' < "$c" | grep -oE 'export +(\{[^}]*\}|(function|const|let) +[A-Za-z0-9_]+)' |
		sed 's/^export *//; s/^function //; s/^const //; s/^let //' | tr '{},' '   ')"
	have=" $(echo $have) "
	for f in "$n"/*.uc; do
		[ "$f" = "$n/common.uc" ] && continue
		tr '\n' ' ' < "$f" | grep -oE 'import +\{[^}]*\} +from +"common"' | sed 's/.*{//; s/}.*//' | tr ',' '\n'
	done | while read -r name _; do
		[ -n "$name" ] || continue
		case "$have" in *" $name "*) ;; *) echo "$name" ;; esac
	done | sort -u
}

remove_pkgs() {
	[ -n "$1" ] || return 0
	if [ $MGR = apk ]; then apk del $1; else opkg remove $1 --force-depends; fi
}
put_old_back() {  # OLD packages; the files fetched before are the fallback
	for o in $1; do
		if [ $MGR = apk ]; then
			apk add "$o" >/dev/null 2>&1 || apk add --no-network --allow-untrusted "$RUN/pkg/$o"-[0-9]*.apk
		else
			opkg install "$o" >/dev/null 2>&1 || opkg install "$RUN/pkg/${o}"_*.ipk
		fi
	done
	/etc/init.d/wpad restart >/dev/null 2>&1
	sleep 2
}

# Replace the WiFi package by one with mesh. Nothing is removed before the
# new one is here and known to fit. Sets OLD_WPAD when it changed something.
OLD_WPAD=; NEW_WPAD=
install_mesh() {
	mesh_ready && return 0
	step package
	old="$(old_wpad)"; new="$(new_wpad "$old")"
	free="$(free_kb)"
	[ -n "$free" ] && [ "$free" -lt 2500 ] && fail "Not enough space on this router: ${free} KB free, the mesh WiFi package needs about 2.5 MB."
	rm -rf "$RUN/pkg"; mkdir -p "$RUN/pkg/new"
	cd "$RUN/pkg" || fail "No room in the router's memory."
	if [ $MGR = apk ]; then
		apk update || fail "Couldn't download the package lists. Check this router's internet."
		apk fetch "$new" hostapd-common $old || fail "Couldn't download $new. This firmware may have no mesh package."
	else
		opkg update || fail "Couldn't download the package lists. Check this router's internet."
		for p in "$new" hostapd-common $old; do
			opkg download "$p" || fail "Couldn't download $p. This firmware may have no mesh package."
		done
	fi
	for f in "$new"[-_][0-9]* hostapd-common[-_][0-9]*; do unpack "$f" "$RUN/pkg/new"; done
	[ -e "$RUN/pkg/new/usr/sbin/wpad" ] || fail "The downloaded mesh package is damaged. Nothing was changed."
	miss="$(scripts_missing "$RUN/pkg/new")"
	[ -n "$miss" ] && fail "This router's firmware is older than its mesh package, and WiFi would stop working (missing: $(echo $miss)). Update the router's firmware first, or use one with wpad-mesh built in. Nothing was changed."
	step install
	OLD_WPAD="$old"; NEW_WPAD="$new"
	remove_pkgs "$old"
	if [ $MGR = apk ]; then apk add "$new"; else opkg install "$new"; fi
	if ! mesh_ready; then
		put_old_back "$old"; wifi up
		fail "The mesh WiFi package didn't install, so the old one was put back."
	fi
	/etc/init.d/wpad restart >/dev/null 2>&1
	sleep 2
}

# A new WiFi package needs a full restart of the WiFi, otherwise a reload does.
wifi_apply() {
	if [ -n "$OLD_WPAD" ]; then wifi down; sleep 2; wifi up; else wifi reload; fi
	sleep 3
}
# Wait until the mesh network and N access points are on the air.
wifi_back() {  # N SECONDS
	t=0
	while [ $t -lt "$2" ]; do
		i="$(mesh_if)"
		[ -n "$i" ] && iw dev "$i" info 2>/dev/null | grep -q 'channel ' && [ "$(aps_up)" -ge "$1" ] && return 0
		sleep 3; t=$((t + 3))
	done
	return 1
}
wifi_undo() {
	cp "$RUN/wireless.before" /etc/config/wireless
	if [ -n "$OLD_WPAD" ]; then remove_pkgs "$NEW_WPAD"; put_old_back "$OLD_WPAD"; fi
	wifi down; sleep 2; wifi up
}
wifi_save() {
	mkdir -p "$RUN"; chmod 700 "$RUN"
	cp /etc/config/wireless "$RUN/wireless.before" || fail "No room in the router's memory."
}

mesh_section() {  # RADIO ID KEY
	uci set wireless.$SEC=wifi-iface
	uci set wireless.$SEC.device="$1"
	uci set wireless.$SEC.mode=mesh
	uci set wireless.$SEC.mesh_id="$2"
	uci set wireless.$SEC.encryption=sae
	uci set wireless.$SEC.key="$3"
	uci set wireless.$SEC.mesh_fwding=1
	uci -q delete wireless.$SEC.disabled
}

# --- Main router --------------------------------------------------------------

main_setup() {
	step check
	r="$(radio5)"; [ -n "$r" ] || fail "This router has no 5 GHz WiFi, which the mesh needs."
	[ "$(uci -q get wireless.$r.disabled)" = 1 ] && fail "The 5 GHz radio is off. Turn it on first (WiFi page)."
	[ -n "$(mesh_phy)" ] || fail "This router's WiFi driver doesn't support mesh (802.11s)."
	wifi_save
	aps="$(aps_up)"
	install_mesh

	step mesh
	# Mesh routers can't follow a channel that changes: fix it, outside the
	# radar channels (they need a wait of a minute or more).
	ch="$(uci -q get wireless.$r.channel)"
	case "$ch" in 36|40|44|48|149|153|157|161) ;; *) ch=36 ;; esac
	key="$(uci -q get wireless.$SEC.key)"
	[ -n "$key" ] || key="$(head -c 24 /dev/urandom | hexdump -v -e '1/1 "%02x"')"
	id="$(uci -q get wireless.$SEC.mesh_id)"
	[ -n "$id" ] || id="doorman-$(head -c 3 /dev/urandom | hexdump -v -e '1/1 "%02x"')"
	uci set wireless.$r.htmode="$(fit_mode "$(uci -q get wireless.$r.htmode)")"
	uci set wireless.$r.channel="$ch"
	mesh_section "$r" "$id" "$key"
	uci set wireless.$SEC.network=lan
	uci commit wireless
	wifi_apply
	if ! wifi_back "$aps" 60; then
		wifi_undo
		fail "WiFi didn't come back with the mesh on, so everything was put back as it was."
	fi
	rm -rf "$RUN"
	finish
}

main_remove() {
	if uci -q delete wireless.$SEC; then
		uci commit wireless
		wifi reload
	fi
	finish
}

# --- Main router: preparing a new router over a cable -------------------------
#
# A freshly installed OpenWrt router has the same address as the main one and
# gives out addresses too, so it must not meet the home network. The unused LAN
# ports are taken out of the home network, the new router is plugged into one
# of them and found by its IPv6 link-local address (which can't clash). The app
# then reaches it through a tunnel on this router, sets its password and its
# own address, and only then the port goes back. Nothing of this is saved in
# the settings: a restart puts every port back by itself.

LNK=/tmp/doorman-link            # ports: taken out; hold: the new router's
RULE=doorman-link                # marks our firewall rules

net() { cat "/sys/class/net/$1/$2" 2>/dev/null; }
uptime_s() { cut -d. -f1 /proc/uptime; }

# LAN ports that are single network ports (no WiFi, VLANs or tunnels).
lan_ports() {
	for p in /sys/class/net/"$(lan_dev)"/brif/*; do
		p="${p##*/}"
		[ -e "/sys/class/net/$p/phy80211" ] || [ -e "/sys/class/net/$p/tun_flags" ] && continue
		case "$(sed -n 's/^DEVTYPE=//p' "/sys/class/net/$p/uevent" 2>/dev/null)" in ''|dsa) ;; *) continue ;; esac
		[ "$p" = "*" ] || echo "$p"
	done
}
free_ports() { for p in $(lan_ports); do [ "$(net "$p" carrier)" = 0 ] && echo "$p"; done; }

# Why this router can't do it, or nothing.
link_problem() {
	b="$(lan_dev)"
	[ -d "/sys/class/net/$b/brif" ] || { echo "its home network has no separate LAN ports"; return; }
	[ "$(net "$b" bridge/vlan_filtering)" = 1 ] && { echo "its LAN ports use VLANs"; return; }
	command -v swconfig >/dev/null 2>&1 && [ -n "$(swconfig list 2>/dev/null)" ] && { echo "this model can't separate single LAN ports"; return; }
	command -v dbclient >/dev/null 2>&1 || { echo "it has no SSH client (dbclient)"; return; }
	[ -d /proc/sys/net/ipv6/conf ] || { echo "IPv6 is missing from its firmware"; return; }
	command -v fw3 >/dev/null 2>&1 && ! command -v fw4 >/dev/null 2>&1 && { echo "its firewall is an older kind"; return; }
	[ -n "$(free_ports)$(cat $LNK/ports 2>/dev/null)" ] || echo "all its LAN ports are in use"
}

fw_open() {  # PORT; the answers to our search, nothing else
	nft list chain inet fw4 input >/dev/null 2>&1 || return 0
	nft list chain inet fw4 input | grep -q "\"$1\".*$RULE" && return 0
	nft insert rule inet fw4 input iifname "$1" icmpv6 type '{ nd-neighbor-solicit, nd-neighbor-advert, echo-reply }' accept comment "$RULE"
}
fw_close() {
	nft -a list chain inet fw4 input 2>/dev/null | sed -n "s/.*$RULE.*# handle \([0-9]*\)\$/\1/p" | while read -r h; do
		nft delete rule inet fw4 input handle "$h"
	done
}

port_out() {  # PORT
	grep -qx "$1" $LNK/ports 2>/dev/null && return 0
	echo "$1" >> $LNK/ports
	ip link set "$1" nomaster
	echo 0 > "/proc/sys/net/ipv6/conf/$1/accept_ra"
	echo 0 > "/proc/sys/net/ipv6/conf/$1/disable_ipv6"
	ip link set "$1" up
	if [ -e "/sys/class/net/$(lan_dev)/brif/$1" ]; then port_back "$1"; return 1; fi
}
port_back() {  # PORT
	ip link set "$1" master "$(lan_dev)"
	echo 1 > "/proc/sys/net/ipv6/conf/$1/disable_ipv6"
	[ -e "/sys/class/net/$(lan_dev)/brif/$1" ] || /etc/init.d/network restart
	sed -i "/^$1\$/d" $LNK/ports
}
# Unused ports out; one that was unplugged meanwhile becomes unused too.
ports_out() { for p in $(free_ports); do port_out "$p"; done; }

node_run() {  # ADDRESS COMMAND; a new router lets root in without a password
	# The password only keeps dbclient from asking for one.
	DROPBEAR_PASSWORD=- dbclient -y -y -T -l root "$1" "$2" >$LNK/ssh.out 2>$LNK/ssh.err </dev/null &
	pid=$!; t=0
	while kill -0 $pid 2>/dev/null; do
		[ $t -ge 20 ] && kill $pid 2>/dev/null
		sleep 1; t=$((t + 1))
	done
	cat $LNK/ssh.out
}

# Looks for a new router on PORT. Sets NODE; NODE_PW=1 when it has a password.
link_find() {  # PORT
	NODE=; NODE_PW=
	own="$(ip -6 addr show dev "$1" | sed -n 's/.*inet6 \(fe80[^/]*\).*/\1/p')"
	# ff02::2 is answered by routers only, not by a computer that was switched on.
	for a in $(ping -6 -c2 -w3 "ff02::2%$1" 2>/dev/null | grep -oE 'fe80:[0-9a-f:]*[0-9a-f]' | sort -u); do
		[ "$a" = "$own" ] && continue
		if [ "$(node_run "$a%$1" '[ -f /etc/openwrt_release ] && echo openwrt')" = openwrt ]; then NODE="$a%$1"; return 0; fi
		# It talked SSH but didn't let us in. Twice, as it may still be starting.
		grep -q 'hostkey check' $LNK/ssh.err || continue
		refused=$((refused + 1))
		[ $refused -ge 2 ] && { NODE="$a%$1"; NODE_PW=1; return 0; }
	done
	return 1
}

# Ports go back when the new router is ready, or when nothing is plugged in.
# A router that isn't ready stays apart until its cable is out.
link_end() {
	trap - EXIT
	[ -n "$TUNNEL" ] && kill "$TUNNEL" 2>/dev/null
	for p in $(cat $LNK/ports 2>/dev/null); do
		[ -z "$LINK_OK" ] && grep -qx "$p" $LNK/hold 2>/dev/null && [ "$(net "$p" carrier)" = 1 ] && continue
		port_back "$p"
	done
	fw_close
	if [ -s $LNK/ports ]; then
		cp "$0" $LNK/mesh.sh
		setsid sh $LNK/mesh.sh link-rest >/dev/null 2>&1 </dev/null &
	else rm -rf $LNK; fi
}
link_rest() {
	echo $$ > $LNK/rest.pid
	while [ -s $LNK/ports ]; do
		sleep 2
		for p in $(cat $LNK/ports); do [ "$(net "$p" carrier)" = 1 ] || port_back "$p"; done
	done
	rm -rf $LNK
}

main_link() {
	if [ -f $LNK/rest.pid ]; then kill "$(cat $LNK/rest.pid)" 2>/dev/null; rm -f $LNK/rest.pid; fi
	why="$(link_problem)"; [ -n "$why" ] && fail "This router can't prepare the second one by cable: $why."
	mkdir -p $LNK; chmod 700 $LNK; rm -f $LNK/close
	TUNNEL=; LINK_OK=; NODE=; refused=0
	trap link_end EXIT; trap 'exit 1' INT TERM HUP
	step ports
	ports_out
	[ -s $LNK/ports ] || fail "The LAN ports couldn't be separated on this router."

	step plug
	end=$(( $(uptime_s) + 300 )); since=; hinted=
	while [ -z "$NODE" ]; do
		[ -e $LNK/close ] && fail "Stopped."
		[ "$(uptime_s)" -gt $end ] && fail "No second router was found on the LAN ports for 5 minutes. It needs OpenWrt, and the cable must be in one of its LAN ports."
		ports_out
		seen=
		for p in $(cat $LNK/ports); do
			[ "$(net "$p" carrier)" = 1 ] || continue
			seen=1
			fw_open "$p"
			link_find "$p" && { PORT="$p"; break; }
		done
		# Plugged in but silent: often the WAN port, or it is still starting.
		if [ -z "$seen" ]; then since=
		elif [ -z "$since" ]; then since=$(uptime_s)
		elif [ -z "$hinted" ] && [ $(( $(uptime_s) - since )) -gt 40 ]; then hinted=1; info "hint=silent"; fi
		[ -n "$NODE" ] || sleep 1
	done
	echo "$PORT" >> $LNK/hold
	[ -n "$NODE_PW" ] && fail "The second router already has a password (or isn't OpenWrt). Reset it to fresh OpenWrt, or set it up by hand. Unplug the cable first."

	step found
	info "model=$(node_run "$NODE" 'cat /tmp/sysinfo/model')"
	# The app accepts only these keys when it connects through the tunnel.
	for k in $(node_run "$NODE" 'for f in /etc/dropbear/dropbear_*_host_key; do dropbearkey -y -f $f; done' | awk '/^(ssh|ecdsa)-/ {print $2}'); do info "hostkey=$k"; done
	ip4="$(ip -4 addr show dev "$(lan_dev)" | sed -n 's/.*inet \([0-9.]*\).*/\1/p' | head -n1)"
	port=8022; while netstat -ltn 2>/dev/null | grep -q ":$port "; do port=$((port + 1)); done
	DROPBEAR_PASSWORD=- dbclient -y -y -T -N -K 15 -L "$ip4:$port:127.0.0.1:22" -l root "$NODE" >/dev/null 2>&1 </dev/null &
	TUNNEL=$!
	t=0
	until netstat -ltn 2>/dev/null | grep -q ":$port "; do
		[ $t -ge 15 ] && fail "The connection to the second router didn't work. Unplug the cable and try again."
		sleep 1; t=$((t + 1))
	done
	info "address=$ip4"
	info "port=$port"

	step open
	end=$(( $(uptime_s) + 600 )); out=0
	while [ ! -e $LNK/close ]; do
		[ "$(uptime_s)" -gt $end ] && fail "The app didn't finish within 10 minutes. Unplug the cable and try again."
		if [ "$(net "$PORT" carrier)" = 1 ]; then out=0; else out=$((out + 1)); fi
		[ $out -gt 20 ] && fail "The cable was unplugged too early. Try again and leave it in until the app says so."
		sleep 1
	done
	[ "$(cat $LNK/close)" = ok ] || fail "Stopped. Unplug the cable between the two routers."
	LINK_OK=1
	link_end
	finish
}

# --- Second router ------------------------------------------------------------

set_clock() {  # a router without a clock battery rejects downloads (TLS)
	[ -n "$1" ] || return 0
	d=$(( $(date +%s) - $1 )); [ $d -lt 0 ] && d=$(( -d ))
	[ $d -gt 3600 ] && date -u -s "@$1" >/dev/null 2>&1
	return 0
}

lan_dev() { uci -q get network.lan.device || echo br-lan; }
lan_mac() { cat "/sys/class/net/$(lan_dev)/address" 2>/dev/null; }

node_check() {
	[ -f /etc/openwrt_release ] || fail "This isn't an OpenWrt router."
	. /etc/openwrt_release
	[ -n "$1" ] && [ "$(lan_mac)" = "$1" ] && fail "This address belongs to your main router. Connect this phone to the second router, then try again."
	[ "$2" != new ] && grep -q '^root::' /etc/shadow && fail "The second router has no password, so anyone on your WiFi could control it. Set one first: open its address in a browser, then System → Administration."
	info "model=$(cat /tmp/sysinfo/model 2>/dev/null)"
	info "release=$DISTRIB_RELEASE"
	[ -n "$(uci -q get network.lan.ipaddr)" ] || fail "This router has no normal home network (LAN), so it can't be added automatically."
	[ -n "$(radio5)" ] || fail "This router has no 5 GHz WiFi, which the mesh needs."
	[ -n "$(mesh_phy)" ] || fail "This router's WiFi driver doesn't support mesh (802.11s)."
	info "ready=$(mesh_ready && echo 1 || echo 0)"
	info "joined=$([ "$(uci -q get wireless.$SEC.network)" = lan ] && echo 1 || echo 0)"
	finish
}

node_password() {  # the new password comes on stdin
	IFS= read -r pw
	[ ${#pw} -ge 8 ] || fail "The password needs at least 8 characters."
	printf '%s\n%s\n' "$pw" "$pw" | passwd root >/dev/null 2>&1
	grep -q '^root:[^:*!]' /etc/shadow || fail "The password couldn't be set on the second router."
	finish
}

# Safe to meet the home network: own address, and not giving out addresses.
node_ready() {  # IP
	info "ready=$([ -e "$RUN/moved" ] && [ "$(uci -q get dhcp.lan.ignore)" = 1 ] && ip -4 addr show dev "$(lan_dev)" | grep -q "inet $1/" && echo 1 || echo 0)"
	finish
}

# The settings from before are kept once, so node-leave can put them back.
keep_before() {
	[ -f "$KEEP/network" ] && return
	mkdir -p "$KEEP"; chmod 700 "$KEEP"
	for c in wireless dhcp network; do
		cp /etc/config/$c "$KEEP/$c" || fail "Couldn't save this router's settings, so nothing was changed."
	done
	grep -qx "$KEEP/" /etc/sysupgrade.conf 2>/dev/null || echo "$KEEP/" >> /etc/sysupgrade.conf
}
restore_before() {
	[ -f "$KEEP/network" ] || return 1
	for c in wireless dhcp network; do cp "$KEEP/$c" /etc/config/$c; done
	rm -rf "$KEEP"
	sed -i "\\#^$KEEP/\$#d" /etc/sysupgrade.conf
}
reload_lan() {
	/etc/init.d/network reload
	/etc/init.d/dnsmasq restart
	[ -x /etc/init.d/odhcpd ] && /etc/init.d/odhcpd restart
}

node_address() {  # IP MASK GATEWAY NOW
	for x in "$1" "$2" "$3"; do
		echo "$x" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || fail "Bad address: $x"
	done
	set_clock "$4"
	keep_before
	uci -q delete network.lan.ipaddr
	uci set network.lan.proto=static
	uci set network.lan.ipaddr="$1"
	uci set network.lan.netmask="$2"
	uci set network.lan.gateway="$3"
	uci -q delete network.lan.dns
	uci set network.lan.dns="$3"
	# Its own internet connection would lead into the same network: off.
	for w in wan wan6; do [ "$(uci -q get network.$w)" = interface ] && uci set network.$w.auto=0; done
	uci commit network
	# The main router gives out the addresses.
	uci set dhcp.lan=dhcp
	uci set dhcp.lan.interface=lan
	uci set dhcp.lan.ignore=1
	for x in dhcpv4 dhcpv6 ra; do uci set dhcp.lan.$x=disabled; done
	uci commit dhcp
	mkdir -p "$RUN"; chmod 700 "$RUN"; rm -f "$RUN/moved"
	echo "@@done"
	# The phone loses the connection now. If the main router isn't reached
	# within half an hour (cable never plugged in), the old settings return.
	(
		sleep 2
		reload_lan
		touch "$RUN/moved"
		n=0
		while [ $n -lt 180 ]; do
			sleep 10; n=$((n + 1))
			ping -c1 -W2 "$3" >/dev/null 2>&1 && exit 0
		done
		restore_before && { reload_lan; wifi reload; }
	) >/dev/null 2>&1 </dev/null &
	exit 0
}

j() { jsonfilter -i "$RUN/profile" -e "$1" 2>/dev/null; }

node_setup() {  # NOW; the profile from the main router's API comes on stdin
	set_clock "$1"
	mkdir -p "$RUN"; chmod 700 "$RUN"
	cat > "$RUN/profile"
	trap 'rm -f "$RUN/profile"' EXIT
	id="$(j '@.mesh.id')"; key="$(j '@.mesh.key')"; gw="$(j '@.main_ip')"
	{ [ -n "$id" ] && [ ${#key} -ge 8 ] && [ -n "$gw" ]; } || fail "The main router's mesh settings didn't arrive."
	[ "$(lan_mac)" = "$(j '@.main_mac')" ] && fail "This address belongs to your main router."
	[ "$(uci -q get wireless.$SEC.network)" = lan ] && fail "This router is already part of a mesh."
	step check
	ping -c3 -W2 "$gw" >/dev/null 2>&1 || fail "The second router can't reach the main router at $gw. Plug a cable from a LAN port of one into a LAN port of the other (not WAN)."
	echo "$gw" > "$RUN/gateway"
	keep_before
	wifi_save
	install_mesh

	step mesh
	r="$(radio5)"; country="$(j '@.mesh.country')"
	uci set wireless.$r.channel="$(j '@.mesh.channel')"
	uci set wireless.$r.htmode="$(fit_mode "$(j '@.mesh.htmode')")"
	# This router's own WiFi names make room for the main router's.
	for s in $(sections wifi-iface); do uci set "wireless.$s.disabled=1"; done
	n=0; while uci -q delete wireless.dm_ap$n; do n=$((n + 1)); done
	# The mesh network, not on the LAN yet: the cable is still in.
	mesh_section "$r" "$id" "$key"
	uci -q delete wireless.$SEC.network
	# A fixed address: the main router names mesh routers by it, and the one
	# OpenWrt picks itself can change when the router restarts.
	mac="$(uci -q get wireless.$SEC.macaddr)"
	case "$mac" in ??:??:??:??:??:??) ;; *) mac="02$(head -c 5 /dev/urandom | hexdump -v -e '1/1 ":%02x"')" ;; esac
	uci set wireless.$SEC.macaddr="$mac"
	want=0; n=0
	while [ -n "$(j "@.wifi[$n].ssid")" ]; do
		band="$(j "@.wifi[$n].band")"
		for d in $(sections wifi-device); do
			[ "$(radio_band "$d")" = "$band" ] || continue
			uci set wireless.dm_ap$want=wifi-iface
			uci set wireless.dm_ap$want.device="$d"
			uci set wireless.dm_ap$want.mode=ap
			uci set wireless.dm_ap$want.network=lan
			for o in ssid encryption key hidden isolate ieee80211w; do
				v="$(j "@.wifi[$n].$o")"
				[ -n "$v" ] && uci set "wireless.dm_ap$want.$o=$v"
			done
			[ "$band" = 2g ] && uci set wireless.$d.channel="$(j '@.channel_2g')"
			want=$((want + 1))
			break
		done
		n=$((n + 1))
	done
	for d in $(sections wifi-device); do
		uci -q delete wireless.$d.disabled
		[ -n "$country" ] && uci set wireless.$d.country="$country"
	done
	uci commit wireless
	wifi_apply
	if ! wifi_back "$want" 60; then
		wifi_undo
		fail "WiFi didn't start on the second router with these settings, so its WiFi was put back as it was."
	fi
	rm -rf "$RUN/pkg"
	step link
	t=0
	until peer_up; do
		[ $t -ge 60 ] && fail "The two routers don't find each other over WiFi. Put them in the same room and try again."
		sleep 3; t=$((t + 3))
	done
	i="$(mesh_if)"
	info "signal=$(iw dev "$i" station dump | awk '$1 == "signal:" {print $2; exit}')"
	info "mesh_mac=$(cat "/sys/class/net/$i/address")"
	info "lan_mac=$(lan_mac)"
	info "wifi=$want"
	finish
}

# Cable and mesh together would be a loop that stops the whole network. So the
# mesh goes on the LAN only when the main router is gone from the LAN while
# the mesh link to it is up: then the cable is really out, and it isn't just
# the main router restarting.
node_join() {
	mkdir -p "$RUN"; chmod 700 "$RUN"
	[ "$(uci -q get wireless.$SEC)" = wifi-iface ] || fail "The mesh isn't set up on this router."
	[ "$(uci -q get wireless.$SEC.network)" = lan ] && { echo joined > "$RUN/state"; finish; }
	gw="$(cat "$RUN/gateway" 2>/dev/null || uci -q get network.lan.gateway)"
	[ -n "$gw" ] || fail "The main router's address is missing."
	if [ "$(cat "$RUN/state" 2>/dev/null)" = waiting ] && kill -0 "$(cat "$RUN/pid" 2>/dev/null)" 2>/dev/null; then finish; fi
	echo waiting > "$RUN/state"
	cp "$0" "$RUN/mesh.sh"
	setsid sh "$RUN/mesh.sh" join-loop "$gw" >/dev/null 2>&1 </dev/null &
	finish
}

join_loop() {  # GATEWAY
	echo $$ > "$RUN/pid"
	gw="$1"; gone=0; t=0
	while [ $gone -lt 4 ]; do
		[ $t -gt 3600 ] && { echo timeout > "$RUN/state"; exit 1; }
		if ping -c1 -W1 "$gw" >/dev/null 2>&1; then gone=0
		elif peer_up; then gone=$((gone + 1))
		else gone=0; fi
		sleep 1; t=$((t + 1))
	done
	echo joining > "$RUN/state"
	# Spanning tree: if someone plugs the cable in again, one path is blocked.
	i=0
	while [ "$(uci -q get network.@device[$i])" = device ]; do
		[ "$(uci -q get network.@device[$i].name)" = "$(lan_dev)" ] && uci set network.@device[$i].stp=1
		i=$((i + 1))
	done
	uci commit network
	uci set wireless.$SEC.network=lan; uci commit wireless
	/etc/init.d/network reload
	wifi reload
	n=0
	while [ $n -lt 30 ]; do
		sleep 4; n=$((n + 1))
		ping -c1 -W2 "$gw" >/dev/null 2>&1 && { echo joined > "$RUN/state"; exit 0; }
	done
	# Not reached over the mesh: off the LAN again, so the cable is safe to use.
	uci -q delete wireless.$SEC.network; uci commit wireless
	wifi reload
	echo failed > "$RUN/state"
	exit 1
}

node_status() {
	s="$(cat "$RUN/state" 2>/dev/null)"
	if [ -z "$s" ]; then [ "$(uci -q get wireless.$SEC.network)" = lan ] && s=joined || s=none; fi
	info "state=$s"
	info "peer=$(peer_up && echo 1 || echo 0)"
	finish
}

node_leave() {
	restore_before || fail "This router has no saved settings from before the mesh."
	rm -rf "$RUN"
	echo "@@done"
	( sleep 2; reload_lan; wifi reload ) >/dev/null 2>&1 </dev/null &
	exit 0
}

case "$1" in
main-setup)   main_setup ;;
main-remove)  main_remove ;;
main-link)    main_link ;;
link-rest)    link_rest ;;
link-problem) link_problem ;;
node-check)   node_check "$2" "$3" ;;
node-password) node_password ;;
node-ready)   node_ready "$2" ;;
node-address) node_address "$2" "$3" "$4" "$5" ;;
node-setup)   node_setup "$2" ;;
node-join)    node_join ;;
join-loop)    join_loop "$2" ;;
node-status)  node_status ;;
node-leave)   node_leave ;;
scripts-missing) scripts_missing "$2" ;;
*) fail "usage: mesh.sh main-setup|main-remove|main-link|node-check|node-password|node-address|node-setup|node-join|node-status|node-leave" ;;
esac
