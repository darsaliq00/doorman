// Doorman relay: reach another device's Doorman through this router's Tailscale.
//
// A switch or access point can be too small for Tailscale. This router then
// opens one port per device to the tailnet, and only to the tailnet, and passes
// it on to that device's Doorman (port 8099, nothing else on it). The device
// still asks for its own key, so this router never needs to know it.
//
// doorman:   config relay 'relay_8101'            mac, ip, port, name
// firewall:  config redirect 'doorman_relay_8101'
//            config nat 'doorman_relay_nat_8101'  answers come back through here
//                                                 also when the device's way out is another router
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const API = 8099, FIRST = 8101, LAST = 8120;
const ZONE_LAN = 'lan';

function is_ip(x) {
	let m = match('' + (x ?? ''), /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/s);
	return !!m && +m[1] > 0 && +m[1] < 224 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

function all(c) {
	let out = [];
	c.foreach('doorman', 'relay', (s) => { if (is_ip(s.ip) && +s.port >= FIRST && +s.port <= LAST) push(out, { mac: s.mac ?? '', ip: s.ip, port: +s.port, name: s.name ?? '' }); });
	return out;
}

function tailscale_ip() { return trim(core.sh('tailscale ip -4 2>/dev/null | head -1')); }

function list() { return { relays: all(core.cursor()), tailscale_ip: tailscale_ip() }; }

// The firewall zone of the home network.
function lan_zone(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => {
		let n = type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ');
		if ('lan' in n) z ??= s.name;
	});
	return z ?? ZONE_LAN;
}

// Make the firewall match the list. Returns whether anything changed.
function sync(c) {
	let zone = core.ts_zone(c), lan = lan_zone(c), want = {}, old = [], changed = false;
	if (zone) for (let r in all(c)) {
		want['doorman_relay_' + r.port] = { '.type': 'redirect', name: 'Doorman-Relay-' + r.port, src: zone, proto: 'tcp', src_dport: '' + r.port,
			dest: lan, dest_ip: r.ip, dest_port: '' + API, target: 'DNAT', reflection: '0' };
		want['doorman_relay_nat_' + r.port] = { '.type': 'nat', name: 'Doorman-Relay-Back-' + r.port, src: lan, proto: 'tcp', src_ip: '100.64.0.0/10',
			dest_ip: r.ip, dest_port: '' + API, target: 'MASQUERADE' };
	}
	for (let t in ['redirect', 'nat'])
		c.foreach('firewall', t, (s) => { if (match(s['.name'], /^doorman_relay_/) && !want[s['.name']]) push(old, s['.name']); });
	for (let n in old) { c.delete('firewall', n); changed = true; }
	for (let n, w in want) {
		if (c.get('firewall', n) != w['.type']) { c.set('firewall', n, w['.type']); changed = true; }
		for (let k, v in w) if (k != '.type' && c.get('firewall', n, k) != v) { c.set('firewall', n, k, v); changed = true; }
	}
	if (changed) {
		c.commit('firewall');
		system('/etc/init.d/firewall reload >/dev/null 2>&1');
	}
	return changed;
}

function mac_of(ip) {
	for (let line in split(fs.readfile('/proc/net/arp') ?? '', '\n')) {
		let f = split(trim(line), /\s+/);
		if (f[0] == ip && length(f) >= 6 && f[3] != '00:00:00:00:00:00') return lc(f[3]);
	}
	return '';
}

function label(x) { x = trim(replace('' + (x ?? ''), /[[:cntrl:]]/gs, '')); return length(x) > 120 ? '' : x; }

function add(ip, name) {
	ip = trim('' + (ip ?? ''));
	if (!is_ip(ip)) return { error: 'give the address of the device, like 192.168.1.2' };
	let c = core.cursor();
	if (!core.ts_zone(c)) return { error: 'Tailscale is not set up on this router' };
	let ts = tailscale_ip();
	if (!is_ip(ts)) return { error: 'this router is not signed in to Tailscale' };
	// Only a device in this router's home network, and not the router itself.
	let way = core.sh('ip -4 route get ' + ip + ' 2>/dev/null');
	if (match(way, /^local /) || index(way, ' via ') >= 0 || index(way, ' dev ' + core.settings().lan + ' ') < 0)
		return { error: sprintf('%s is not a device in this router\'s home network', ip) };
	let hello = core.parse_json(core.sh(sprintf('uclient-fetch -q -T 6 -O - "http://%s:%d/cgi-bin/api?a=web_hello" 2>/dev/null', ip, API)), null);
	if (type(hello) != 'object' || type(hello.router) != 'string') return { error: sprintf('no Doorman answers at %s', ip) };

	let mac = mac_of(ip), have = all(c), used = {}, port = null;
	for (let r in have) {
		used[r.port] = true;
		if (r.ip == ip || (length(mac) && r.mac == mac)) port ??= r.port;
	}
	if (!port) {
		c.foreach('firewall', 'redirect', (s) => { used[+(s.src_dport ?? 0)] = true; });
		let busy = core.sh('netstat -ltn');
		for (let p = FIRST; p <= LAST && !port; p++) if (!used[p] && index(busy, ':' + p + ' ') < 0) port = p;
	}
	if (!port) return { error: 'too many devices go through this router already' };
	let s = 'relay_' + port;
	c.set('doorman', s, 'relay');
	c.set('doorman', s, 'ip', ip);
	c.set('doorman', s, 'port', '' + port);
	c.set('doorman', s, 'name', label(name) || label(hello.router));
	if (length(mac)) c.set('doorman', s, 'mac', mac);
	else c.delete('doorman', s, 'mac');
	c.commit('doorman');
	sync(c);
	return { ok: true, port, ip, tailscale_ip: ts, name: c.get('doorman', s, 'name') };
}

function del(port) {
	let c = core.cursor(), s = 'relay_' + int(+(port ?? 0));
	if (c.get('doorman', s) != 'relay') return { error: 'no such device' };
	let name = c.get('doorman', s, 'name') ?? '';
	c.delete('doorman', s);
	c.commit('doorman');
	sync(c);
	return { ok: true, name };
}

// Called by the watcher: a device that got another address is followed.
function tick() {
	let c = core.cursor(), have = all(c), moved = false;
	if (!length(have)) return;
	let seen = require('doorman.devices').load_seen();
	for (let r in have) {
		let v = length(r.mac) ? seen[r.mac] : null;
		if (!v || !is_ip(v.ip) || v.ip == r.ip || core.now() - (v.last ?? 0) > 60) continue;
		c.set('doorman', 'relay_' + r.port, 'ip', v.ip);
		moved = true;
	}
	if (moved) { c.commit('doorman'); sync(c); }
}

return { list, add, del, tick, sync };
