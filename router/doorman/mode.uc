// Doorman router mode: "router" (the normal OpenWrt setup: own internet
// connection, DHCP, NAT) or "ap" (access point behind another router: the
// WAN port joins the LAN bridge, the LAN gets its address from the main
// router or a fixed one in its network, and this router hands out no
// addresses, so every device gets its address from the main router).
//
// Going to "ap" first keeps a copy of the network, DHCP and firewall
// settings in /etc/doorman/router_mode/, and going back to "router" puts
// that copy back. Both go through core.apply(): if the app can't confirm
// within 90 seconds (for example because the router is no longer
// reachable), the router undoes the change by itself.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const BACKUP = '/etc/doorman/router_mode';
const CONFIGS = ['network', 'dhcp', 'firewall'];
const SERVICES = ['/etc/init.d/network reload', '/etc/init.d/odhcpd reload', '/etc/init.d/dnsmasq reload',
	'/etc/init.d/firewall reload'];

function is_ip(x) {
	let m = match('' + (x ?? ''), /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/s);
	return m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

function bridge_section(c, name) {
	let sec = null;
	c.foreach('network', 'device', (s) => { if (s.name == name && s.type == 'bridge') sec = s['.name']; });
	return sec;
}

function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split('' + v, /[ ,]+/); }

function is_switch(c) {
	let wan = false, radio = false;
	c.foreach('network', 'interface', (s) => { if (match(s['.name'], /^(wan|wwan)/) && (s.proto ?? 'none') != 'none') wan = true; });
	c.foreach('wireless', 'wifi-device', () => { radio = true; });
	return !wan && !radio && (length(c.get('network', 'lan', 'gateway') ?? '') > 0 || c.get('network', 'lan', 'proto') == 'dhcp');
}

// Does this router give the home network its addresses?
function hands_out(c) {
	let dhcpd = c.get('dhcp', 'odhcpd', 'maindhcp') == '1';
	if (!dhcpd && !length(fs.glob('/etc/rc.d/S*dnsmasq'))) return false;
	let on = false;
	c.foreach('dhcp', 'dhcp', (s) => {
		if ((s.interface ?? s['.name']) == 'lan' && s.ignore != '1' && s.dhcpv4 != 'disabled') on = true;
	});
	return on;
}

// Is any interface set up to bring the internet in, whatever its name?
const DIALS = ['dhcp', 'pppoe', 'pppoa', 'ppp', 'pptp', 'l2tp', '3g', 'qmi', 'mbim', 'ncm', 'wwan', 'modemmanager'];
function has_internet_port(c) {
	let lan = c.get('network', 'lan', 'device') ?? 'br-lan', found = false;
	c.foreach('network', 'interface', (s) => {
		let name = s['.name'], proto = s.proto ?? 'none', dev = s.device ?? '';
		if (name in ['lan', 'loopback'] || s.disabled == '1' || dev == lan || dev == '@lan') return;
		if (proto in DIALS || (proto == 'static' && (match(name, /^(wan|wwan)/) || length(s.gateway ?? '')))) found = true;
	});
	return found;
}

// An access point someone set up without Doorman (LuCI, or the OpenWrt guide
// for a "dumb AP"): the way out is another router on the home network, which
// also hands out the addresses. All three have to fit, so that a main router
// whose addresses come from another box isn't taken for one.
function by_hand(c) {
	return (length(c.get('network', 'lan', 'gateway') ?? '') > 0 || c.get('network', 'lan', 'proto') == 'dhcp') &&
		!has_internet_port(c) && !hands_out(c);
}

// Access point mode is on when Doorman turned it on and the WAN is still off
// (after an automatic undo the WAN is back, so it counts as router mode), or
// when it was set up by hand.
//
// "switch": OpenWrt on a network switch. No internet port and no WiFi of its
// own, and the way out is another router on the home network.
function doormans_ap(c) { return c.get('doorman', 'main', 'mode') == 'ap' && c.get('network', 'wan', 'disabled') == '1'; }
function current_mode(c) {
	if (is_switch(c)) return 'switch';
	return doormans_ap(c) || by_hand(c) ? 'ap' : 'router';
}

// Is there a main router in front of this device, which does the internet?
function behind() { return current_mode(core.cursor()) != 'router'; }

function status() {
	let c = core.cursor();
	let mode = current_mode(c);
	let ip = c.get('network', 'lan', 'ipaddr') ?? '';
	if (type(ip) == 'array') ip = ip[0] ?? '';
	let hand = mode == 'ap' && !doormans_ap(c);
	return {
		mode,
		by_hand: hand,
		// An old copy says nothing about an access point set up by hand.
		can_restore: !hand && !!fs.stat(BACKUP + '/network'),
		lan: { proto: c.get('network', 'lan', 'proto') ?? 'static', ipaddr: replace(ip, /\/.*/, ''),
			gateway: c.get('network', 'lan', 'gateway') ?? '' },
		wan_device: c.get('network', 'wan', 'device') ?? '',
		dhcp_server: c.get('dhcp', 'lan', 'ignore') != '1',
	};
}

// f: { addr: 'dhcp' | 'static', ipaddr, netmask, gateway, dns }
function to_ap(f) {
	f ??= {};
	let c0 = core.cursor();
	if (current_mode(c0) == 'switch') return { error: 'this is a switch: the main router does the rest' };
	if (current_mode(c0) == 'ap') return { error: 'already in access point mode' };
	// Internet over WiFi can't feed an access point: devices behind it would get
	// no proper address from the main router (that needs a cable).
	if (c0.get('wireless', 'dm_uplink') == 'wifi-iface' && (c0.get('wireless', 'dm_uplink', 'disabled') != '1' || c0.get('wireless', 'dm_uplink', 'dm_parked')))
		return { error: 'Internet over WiFi is on. Access point mode needs a cable to the main router: turn Internet over WiFi off first.' };
	let addr = f.addr == 'static' ? 'static' : 'dhcp';
	if (addr == 'static') {
		if (!is_ip(f.ipaddr) || !is_ip(f.gateway)) return { error: 'a fixed address needs the address and the main router\'s address' };
		if (f.netmask && !is_ip(f.netmask)) return { error: 'bad netmask' };
	}
	// Copy of the router-mode settings, to go back later.
	core.ensure_dir(BACKUP);
	for (let x in CONFIGS) fs.writefile(BACKUP + '/' + x, fs.readfile('/etc/config/' + x) ?? '');

	let r = core.apply(CONFIGS, SERVICES, (c) => {
		let lan_dev = c.get('network', 'lan', 'device') ?? 'br-lan';
		let bridge = replace(lan_dev, /\.[0-9]+$/, '');
		let sec = bridge_section(c, bridge);
		// The WAN port becomes one more LAN port (plug the main router in there).
		let wan_dev = c.get('network', 'wan', 'device') ?? '';
		if (sec && length(wan_dev) && !match(wan_dev, /[.@]/) && fs.stat('/sys/class/net/' + wan_dev)) {
			let ports = as_list(c.get('network', sec, 'ports'));
			if (!(wan_dev in ports)) c.set('network', sec, 'ports', [...ports, wan_dev]);
		}
		for (let w in ['wan', 'wan6']) if (c.get('network', w) == 'interface') c.set('network', w, 'disabled', '1');

		if (addr == 'dhcp') {
			c.set('network', 'lan', 'proto', 'dhcp');
			for (let o in ['ipaddr', 'netmask', 'gateway', 'dns', 'ip6assign']) c.delete('network', 'lan', o);
		} else {
			c.set('network', 'lan', 'proto', 'static');
			c.set('network', 'lan', 'ipaddr', f.ipaddr);
			c.set('network', 'lan', 'netmask', f.netmask || '255.255.255.0');
			c.set('network', 'lan', 'gateway', f.gateway);
			c.set('network', 'lan', 'dns', length(f.dns ?? '') ? as_list(f.dns) : [f.gateway]);
			c.delete('network', 'lan', 'ip6assign');
		}
		// No DHCP / router advertisements from here: the main router does that.
		if (c.get('dhcp', 'lan') == 'dhcp') {
			c.set('dhcp', 'lan', 'ignore', '1');
			c.set('dhcp', 'lan', 'dhcpv6', 'disabled');
			c.set('dhcp', 'lan', 'ra', 'disabled');
		}
	});
	if (r.error) return r;
	// Devices still hold addresses from this router's DHCP: restart WiFi a few
	// seconds later so they reconnect and ask the main router for new ones.
	system('(sleep 5; wifi reload) >/dev/null 2>&1 </dev/null &');
	let d = core.cursor();
	d.set('doorman', 'main', 'mode', 'ap');
	d.commit('doorman');
	core.event('mode', { mode: 'ap', addr });
	return { ...r, mode: 'ap', ipaddr: addr == 'static' ? f.ipaddr : null };
}

// Back to the settings as they were before access point mode.
function to_router() {
	let c0 = core.cursor();
	if (current_mode(c0) != 'ap') return { error: 'already in router mode' };
	if (!doormans_ap(c0)) return { error: 'this access point was set up without Doorman, so there are no router settings to put back: change it in LuCI' };
	if (!fs.stat(BACKUP + '/network')) return { error: 'the router-mode settings are missing; set it up again in LuCI' };
	let files = {};
	for (let x in CONFIGS) files[x] = fs.readfile(BACKUP + '/' + x) ?? '';
	let r = core.apply_files(files, SERVICES);
	if (r.error) return r;
	// Same the other way: devices pick up addresses from this router again.
	system('(sleep 5; wifi reload) >/dev/null 2>&1 </dev/null &');
	let d = core.cursor();
	d.set('doorman', 'main', 'mode', 'router');
	d.commit('doorman');
	core.event('mode', { mode: 'router' });
	// The router's own LAN address again (the app may need it to reach it).
	let ip = null;
	for (let block in split(files.network, /\nconfig /)) {
		if (!match(block, /^(config )?interface '?lan'?/)) continue;
		let m = match(block, /(option|list) ipaddr '?([0-9.]+)/);
		if (m) ip = m[2];
	}
	return { ...r, mode: 'router', ipaddr: ip };
}

// The LAN's DHCP server on or off (also usable in router mode).
function dhcp_server(on) {
	return core.apply(['dhcp'], ['/etc/init.d/odhcpd reload', '/etc/init.d/dnsmasq reload'], (c) => {
		if (c.get('dhcp', 'lan') != 'dhcp') return { error: 'no DHCP settings for the LAN' };
		if (on) {
			c.delete('dhcp', 'lan', 'ignore');
			c.set('dhcp', 'lan', 'dhcpv6', 'server');
			c.set('dhcp', 'lan', 'ra', 'server');
		} else {
			c.set('dhcp', 'lan', 'ignore', '1');
			c.set('dhcp', 'lan', 'dhcpv6', 'disabled');
			c.set('dhcp', 'lan', 'ra', 'disabled');
		}
	});
}

return { status, behind, to_ap, to_router, dhcp_server };
