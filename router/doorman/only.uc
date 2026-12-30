// "Internet only": a new device can be tried without letting it near the
// others. It gets the internet and the router's DNS, but neither reaches the
// other devices at home nor the router's own pages, and they don't reach it.
//
// Everything between two devices has to pass this router's bridge for that:
// - Two devices on one switch or on another access point talk without the
//   router ever hearing it. Nothing can be done about that here.
// - On this router's WiFi, OpenWrt before 25.12 sends every packet between two
//   WiFi devices over the bridge. 25.12 lets the radio pass them on by itself,
//   unless multicast_to_unicast is set: see wifi_ready() and prepare().
'use strict';

let fs = require('fs');
let core = require('doorman.core');

// Addresses that are never on the internet.
const HOME4 = '10.0.0.0/8, 100.64.0.0/10, 169.254.0.0/16, 172.16.0.0/12, 192.168.0.0/16';
const HOME6 = 'fc00::/7, fe80::/10';

// The access points of the home network: [{ id, ifname }].
function points(c) {
	let names = require('doorman.wifi').ifnames(), out = [];
	c.foreach('wireless', 'wifi-iface', (s) => {
		let nets = type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ');
		if ((s.mode ?? 'ap') == 'ap' && s.disabled != '1' && ('lan' in nets) && names[s['.name']]) push(out, { id: s['.name'], ifname: names[s['.name']], isolate: s.isolate == '1' });
	});
	return out;
}

// Does this text of hostapd's settings keep the devices of ifname apart?
function apart(txt, ifname) {
	let mine = false, on = false;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^(interface|bss)=(.*)$/s);
		if (m) { mine = m[2] == ifname; continue; }
		if (mine) { m = match(line, /^ap_isolate=([01])/); if (m) on = m[1] == '1'; }
	}
	return on;
}

// Goes everything between WiFi devices over the bridge?
function wifi_ready() {
	let txt = join('\n', map(fs.glob('/var/run/hostapd-*.conf'), (f) => fs.readfile(f) ?? ''));
	return !length(filter(points(core.cursor()), (p) => !p.isolate && !apart(txt, p.ifname)));
}

// Have the WiFi do that. It restarts once for it, so it waits for a yes.
function prepare() {
	if (wifi_ready()) return { ok: true };
	return core.apply(['wireless'], ['wifi reload'], (c) => {
		for (let p in points(c)) if (!p.isolate) c.set('wireless', p.id, 'multicast_to_unicast', '1');
	});
}

// Why it can't be used here, or null.
function why() {
	let m = require('doorman.mode');
	if (m.behind()) return 'this router is an access point: set it on the main router';
	if (system('nft list table bridge doorman >/dev/null 2>&1') != 0) return 'this router can\'t keep devices apart (the package kmod-nft-bridge is missing)';
	return null;
}

// For the list of devices: is something missing? Only asked when it matters.
function ready() {
	return !length(filter(require('doorman.devices').all(), (d) => d.only && d.state == 'approved')) || !!why() || wifi_ready();
}

function status() {
	let w = why();
	return { can: !w, why: w, wifi: w ? true : wifi_ready() };
}

// The firewall's side (devices.apply_rules): sets and chains for the router's
// own table, and lines for the bridge's.
function rules(macs, lan) {
	if (!length(macs)) return { inet: '', set: '', bridge: '' };
	let set = sprintf('\tset only { type ether_addr; elements = { %s } }\n', join(', ', macs)), nets = [];
	for (let n in require('doorman.networks').list().networks)
		if (n.device != lan && match(n.device, /^[A-Za-z0-9_.-]{1,15}$/s)) push(nets, '"' + n.device + '"');
	nets = uniq(nets);
	let block = (x) => sprintf('\t\tiifname "%s" ether saddr @only %s counter drop\n', lan, x);
	return {
		set,
		inet: set + '\tchain only_forward {\n\t\ttype filter hook forward priority filter - 7; policy accept;\n' +
			block('ip daddr { ' + HOME4 + ' }') + block('ip6 daddr { ' + HOME6 + ' }') + (length(nets) ? block('oifname { ' + join(', ', nets) + ' }') : '') +
			'\t}\n\tchain only_input {\n\t\ttype filter hook input priority filter - 7; policy accept;\n' +
			// It may answer what the router asked it.
			sprintf('\t\tiifname "%s" ether saddr @only ct direction reply accept\n', lan) +
			// DHCP, DNS (also the one for blocked sites, block.uc) and the time.
			block('meta l4proto { tcp, udp } th dport != { 53, 67, 123, 547, 5391-5402 }') + '\t}\n',
		bridge: '\t\tether saddr @only counter drop comment "doorman: internet only"\n\t\tether daddr @only counter drop comment "doorman: internet only"\n',
	};
}

return { status, ready, why, wifi_ready, prepare, rules, apart };
