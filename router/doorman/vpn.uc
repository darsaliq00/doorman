// Doorman VPN: WireGuard profiles from a VPN provider (or another router),
// and which devices use them for their internet.
//
// Each profile N (1-9) is an OpenWrt interface "dmvpnN":
//   network   the interface and its peers; its routes go to their own routing
//             table (1100+N), so the router itself and every device without a
//             VPN keep the normal internet
//   network   rules for packets marked N: networks at home first, then the
//             VPN's table, then (kill switch) nothing
//   firewall  one zone "dmvpn" for all profiles, reachable from every network
//             that has internet
//   doorman   its name, DNS server and kill switch
// A whole network (its WiFi too) can use a profile as well: "netvpn" sections in
// doorman say which, and rules for everything that comes in from that network
// say where it goes. They are in the network settings, not in the firewall, so
// they hold even while Doorman isn't running.
//
// devices.uc marks the packets of the devices that use a profile and sends
// their DNS through the VPN. The mark uses bits 24-27: Tailscale and pbr use
// 16-23, mwan3 8-13.
//
// Keys are only written to /etc/config/network, never returned to the app.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const ZONE = 'dmvpn';
const MAX = 9;
const MASK = 0xf000000;
const CONFIGS = ['network', 'firewall', 'doorman'];
const DEFAULT_DNS = '1.1.1.1';
const MAX_CONF = 16384;

// A list option as it is: an entry may have commas or spaces of its own.
function as_opts(v) { return v == null ? [] : type(v) == 'array' ? v : [v]; }
function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split(trim('' + v), /[ ,]+/); }
function iface(n) { return 'dmvpn' + n; }
function num(id) { let m = match('' + (id ?? ''), /^dmvpn([1-9])$/s); return m ? +m[1] : null; }
function installed() { return !!fs.stat('/usr/bin/wg') && !!fs.stat('/lib/netifd/proto/wireguard.sh'); }
function exists(c, id) { return num(id) != null && c.get('doorman', id) == 'vpn' && c.get('network', id) == 'interface'; }

// netifd only knows protocols that were installed when it started.
function services() {
	let known = system("ubus call network get_proto_handlers 2>/dev/null | grep -q '\"wireguard\"'") == 0;
	return ['/etc/init.d/network ' + (known ? 'reload' : 'restart'), '/etc/init.d/firewall reload', '/usr/bin/doorman apply'];
}

// --- Reading a WireGuard .conf ---

function is_key(k) { return !!match('' + k, /^[A-Za-z0-9+\/]{42}[AEIMQUYcgkosw048]=$/s); }

function is_ip4(x) {
	let m = match('' + x, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/s);
	return !!m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}
function is_ip6(x) { return index('' + x, ':') >= 0 && !!match('' + x, /^[0-9a-fA-F:.]{2,45}$/s); }

// "10.2.0.2" or "10.2.0.2/32" -> "10.2.0.2/32"; null when it isn't an address.
function cidr(x) {
	let p = split(trim('' + x), '/');
	if (length(p) > 2) return null;
	let v4 = is_ip4(p[0]);
	if (!v4 && !is_ip6(p[0])) return null;
	let max = v4 ? 32 : 128;
	if (p[1] != null && (!match(p[1], /^[0-9]{1,3}$/s) || +p[1] > max)) return null;
	return p[0] + '/' + (p[1] ?? max);
}

function parse(text) {
	text = '' + (text ?? '');
	if (!length(trim(text))) return { error: 'the VPN config is empty' };
	// Some Windows editors put a byte order mark in front.
	if (ord(text, 0) == 0xef && ord(text, 1) == 0xbb) text = substr(text, 3);
	if (length(text) > MAX_CONF) return { error: 'that file is too large for a WireGuard config' };
	let me = null, peers = [], cur = null;
	for (let line in split(text, '\n')) {
		line = trim(replace(line, /#.*$/, ''));
		if (!length(line)) continue;
		let s = match(line, /^\[([A-Za-z]+)\]$/s);
		if (s) {
			let name = lc(s[1]);
			if (name == 'interface') cur = me = me ?? {};
			else if (name == 'peer') { cur = {}; push(peers, cur); }
			else cur = null;
			continue;
		}
		let i = index(line, '=');
		if (i < 1 || cur == null) continue;
		let k = lc(trim(substr(line, 0, i))), v = trim(substr(line, i + 1));
		// Address, DNS and AllowedIPs may be given several times.
		cur[k] = (cur[k] != null && k in ['address', 'dns', 'allowedips']) ? cur[k] + ',' + v : v;
	}
	if (!me || !length(peers)) return { error: 'this is not a WireGuard config (it needs [Interface] and [Peer])' };
	for (let k in ['jc', 'jmin', 'jmax', 's1', 's2', 'h1', 'h2', 'h3', 'h4'])
		if (k in me) return { error: 'this is an AmneziaWG config; only plain WireGuard works here' };
	if (!is_key(me.privatekey)) return { error: 'the config has no valid PrivateKey' };

	let out = { private_key: me.privatekey, addresses: [], dns: null, mtu: null, peers: [], full: false, full6: false };
	for (let a in as_list(me.address)) {
		let x = cidr(a);
		if (!x) return { error: 'bad Address in the config: ' + substr(a, 0, 50) };
		push(out.addresses, x);
	}
	if (!length(out.addresses)) return { error: 'the config has no Address' };
	// DNS may also list search domains; only IPv4 servers are used.
	for (let d in as_list(me.dns)) if (!out.dns && is_ip4(d)) out.dns = d;
	if (me.mtu != null) {
		if (!match(me.mtu, /^[0-9]+$/s) || +me.mtu < 1280 || +me.mtu > 9000) return { error: 'bad MTU in the config' };
		out.mtu = me.mtu;
	}

	let half = {};
	for (let p in peers) {
		if (!is_key(p.publickey)) return { error: 'a [Peer] has no valid PublicKey' };
		if (length(p.presharedkey ?? '') && !is_key(p.presharedkey)) return { error: 'bad PresharedKey in the config' };
		let peer = { public_key: p.publickey, preshared_key: p.presharedkey, allowed: [] };
		for (let a in as_list(p.allowedips)) {
			let x = cidr(a);
			if (!x) return { error: 'bad AllowedIPs in the config: ' + substr(a, 0, 50) };
			push(peer.allowed, x);
			half[x] = true;
		}
		if (length(p.endpoint ?? '')) {
			let m = match(p.endpoint, /^\[([0-9a-fA-F:.]+)\]:([0-9]{1,5})$/s) ?? match(p.endpoint, /^([A-Za-z0-9._-]+):([0-9]{1,5})$/s);
			if (!m || +m[2] < 1 || +m[2] > 65535) return { error: 'bad Endpoint in the config' };
			peer.host = m[1];
			peer.port = m[2];
		}
		let ka = p.persistentkeepalive;
		peer.keepalive = match(ka ?? '', /^[0-9]{1,5}$/s) && +ka > 0 && +ka < 65536 ? ka : '25';
		push(out.peers, peer);
	}
	if (!length(filter(out.peers, (p) => p.host))) return { error: 'the config has no Endpoint (the VPN server\'s address)' };
	if (!length(filter(out.peers, (p) => length(p.allowed)))) return { error: 'the config has no AllowedIPs' };
	out.full = !!half['0.0.0.0/0'] || (!!half['0.0.0.0/1'] && !!half['128.0.0.0/1']);
	out.full6 = !!half['::/0'] || (!!half['::/1'] && !!half['8000::/1']);
	// All internet through the VPN, but no DNS server given: a public one,
	// asked through the VPN, so the ISP doesn't see the names.
	if (!out.dns && out.full) out.dns = DEFAULT_DNS;
	return out;
}

// --- Config sections ---

function delete_rules(c, id) {
	for (let x in ['home4', 'vpn4', 'stop4']) c.delete('network', id + '_' + x);
	for (let x in ['home6', 'vpn6', 'stop6']) c.delete('network', id + '_' + x);
}

// Where packets with this profile's mark go, in order.
function write_rules(c, id, kill, full) {
	let n = num(id), mark = sprintf('0x%x/0x%x', n << 24, MASK), prio = 1000 + n * 10;
	delete_rules(c, id);
	let add = (name, kind, p, opts) => {
		let s = id + '_' + name;
		c.set('network', s, kind);
		c.set('network', s, 'mark', mark);
		c.set('network', s, 'priority', '' + p);
		for (let k, v in opts) c.set('network', s, k, v);
	};
	for (let v in ['4', '6']) {
		let kind = v == '4' ? 'rule' : 'rule6';
		// Other networks at home: every route but the default one.
		add('home' + v, kind, prio, { lookup: 'main', suppress_prefixlength: '0' });
		add('vpn' + v, kind, prio + 1, { lookup: '' + (1100 + n) });
		// Nothing else when the VPN is down. IPv6 always stops here for a
		// full VPN: many have no IPv6, and it would go out past the VPN.
		if (full && (v == '6' || kill)) add('stop' + v, kind, prio + 2, { action: 'unreachable' });
	}
}

// --- A whole network through a profile ---

const HAND = ['vs_home', 'vs_vpn', 'vs_stop', 'vs_stop6'];

// Which networks use a profile: { network: { id, by_hand } }. by_hand: rules
// somebody made over SSH, before Doorman could do this.
function net_vpns(c) {
	let out = {};
	if (c.get('network', 'vs_vpn') == 'rule') {
		let net = c.get('network', 'vs_vpn', 'in'), m = match('' + (c.get('network', 'vs_vpn', 'lookup') ?? ''), /^110([1-9])$/s);
		if (net && m && c.get('network', net) == 'interface') out[net] = { id: iface(m[1]), by_hand: true };
	}
	c.foreach('doorman', 'netvpn', (s) => {
		if (s.network && num(s.vpn) && c.get('network', s.network) == 'interface') out[s.network] = { id: s.vpn, by_hand: false };
	});
	return out;
}

function nets_of(c, id) { let all = net_vpns(c); return sort(filter(keys(all), (n) => all[n].id == id)); }

function delete_net_rules(c, net) {
	for (let x in ['home4', 'vpn4', 'stop4', 'home6', 'vpn6', 'stop6']) c.delete('network', 'dmnet_' + net + '_' + x);
}

// After the rules for single devices (1010 to 1092), so a device with a VPN of
// its own keeps that one.
function write_net_rules(c, net, id, kill, full) {
	delete_net_rules(c, net);
	let add = (name, kind, p, opts) => {
		let s = 'dmnet_' + net + '_' + name;
		c.set('network', s, kind);
		c.set('network', s, 'in', net);
		c.set('network', s, 'priority', '' + p);
		for (let k, v in opts) c.set('network', s, k, v);
	};
	for (let v in ['4', '6']) {
		let kind = v == '4' ? 'rule' : 'rule6';
		add('home' + v, kind, 1100, { lookup: 'main', suppress_prefixlength: '0' });
		add('vpn' + v, kind, 1101, { lookup: '' + (1100 + num(id)) });
		if (full && (v == '6' || kill)) add('stop' + v, kind, 1102, { action: 'unreachable' });
	}
}

// Take a network's rules out, the hand-made ones too, with the DNS servers
// that were handed out for them.
function clear_net(c, net) {
	delete_net_rules(c, net);
	c.delete('doorman', 'nv_' + net);
	let hand = filter(HAND, (s) => c.get('network', s, 'in') == net);
	if (!length(hand)) return;
	for (let s in hand) c.delete('network', s);
	let opts = as_opts(c.get('dhcp', net, 'dhcp_option')), rest = filter(opts, (o) => !match(o, /^(6|option:dns-server),/));
	if (length(rest) == length(opts)) return;
	if (length(rest)) c.set('dhcp', net, 'dhcp_option', rest); else c.delete('dhcp', net, 'dhcp_option');
}

// Inside somebody's core.apply(), with network, dhcp and doorman. id: a
// profile, or null for the normal internet. Returns an error or null.
function put_net(c, net, id) {
	if (id && !exists(c, id)) return { error: 'no such VPN profile' };
	clear_net(c, net);
	if (!id) return null;
	c.set('doorman', 'nv_' + net, 'netvpn');
	c.set('doorman', 'nv_' + net, 'network', net);
	c.set('doorman', 'nv_' + net, 'vpn', id);
	write_net_rules(c, net, id, c.get('doorman', id, 'kill') == '1', c.get('doorman', id, 'full') == '1');
	return null;
}

function zone_section(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (s.name == ZONE) z = s; });
	return z;
}

function wan_zones(c) {
	let out = [];
	c.foreach('firewall', 'zone', (s) => {
		if ('wan' in as_list(s.network) || 'wwan' in as_list(s.network) || s.name == 'wan') push(out, s.name);
	});
	return out;
}

// The VPN zone holds every profile, and every network with internet may use
// it. Removed with the last profile.
function sync_firewall(c) {
	let ids = [];
	c.foreach('doorman', 'vpn', (s) => { if (num(s['.name'])) push(ids, s['.name']); });
	let drop = [];
	c.foreach('firewall', 'forwarding', (s) => { if (s.dest == ZONE || s.src == ZONE) push(drop, s['.name']); });
	for (let f in drop) c.delete('firewall', f);
	if (!length(ids)) {
		let z = zone_section(c);
		if (z) c.delete('firewall', z['.name']);
		return;
	}
	let sec = zone_section(c)?.['.name'] ?? 'dmz_vpn';
	c.set('firewall', sec, 'zone');
	c.set('firewall', sec, 'name', ZONE);
	c.set('firewall', sec, 'network', sort(ids));
	c.set('firewall', sec, 'input', 'REJECT');
	c.set('firewall', sec, 'output', 'ACCEPT');
	c.set('firewall', sec, 'forward', 'REJECT');
	c.set('firewall', sec, 'masq', '1');
	c.set('firewall', sec, 'masq6', '1');
	c.set('firewall', sec, 'mtu_fix', '1');
	let wz = wan_zones(c), src = {};
	c.foreach('firewall', 'forwarding', (s) => { if (s.dest in wz && s.src && s.src != '*') src[s.src] = true; });
	for (let s in sort(keys(src))) {
		let f = 'dmvpn_from_' + replace(s, /[^A-Za-z0-9_]/g, '_');
		c.set('firewall', f, 'forwarding');
		c.set('firewall', f, 'src', s);
		c.set('firewall', f, 'dest', ZONE);
	}
}

function delete_network(c, id) {
	let peers = [];
	c.foreach('network', 'wireguard_' + id, (s) => push(peers, s['.name']));
	for (let p in peers) c.delete('network', p);
	delete_rules(c, id);
	c.delete('network', id);
}

function clean_name(x) { return trim(substr(replace(trim('' + (x ?? '')), /[[:cntrl:]]/g, ''), 0, 30)); }

// --- For devices.uc ---

// Profiles that devices can use right now: [{ id, mark, dns }]
function active(c) {
	let out = [];
	c.foreach('doorman', 'vpn', (s) => {
		let id = s['.name'], n = num(id);
		if (!n || !exists(c, id) || c.get('network', id, 'disabled') == '1') return;
		push(out, { id, n, mark: n << 24, dns: is_ip4(s.dns) ? s.dns : null });
	});
	return out;
}

// Networks whose DNS goes to a profile's server: [{ dev, dns }]. Also while the
// profile is off and its kill switch on: names must not go to the ISP then.
function net_dns(c) {
	let out = [];
	for (let net, v in net_vpns(c)) {
		let dev = c.get('network', net, 'device') ?? '', dns = c.get('doorman', v.id, 'dns');
		if (!exists(c, v.id) || !is_ip4(dns) || !match(dev, /^[A-Za-z0-9_.-]{1,15}$/s)) continue;
		if (c.get('network', v.id, 'disabled') == '1' && c.get('doorman', v.id, 'kill') != '1') continue;
		push(out, { dev, dns });
	}
	return out;
}

function names(c) {
	let out = {};
	c.foreach('doorman', 'vpn', (s) => { if (exists(c, s['.name'])) out[s['.name']] = s.name ?? s['.name']; });
	return out;
}

// --- For the app ---

function live(id) {
	let r = { handshake: 0, down: 0, up: 0 };
	// The first line is the interface (with its private key): skipped.
	let lines = split(trim(core.sh('wg show ' + id + ' dump 2>/dev/null')), '\n');
	for (let i = 1; i < length(lines); i++) {
		let f = split(lines[i], '\t');
		if (length(f) < 8) continue;
		if (+f[4] > r.handshake) r.handshake = +f[4];
		r.down += +f[5];
		r.up += +f[6];
	}
	return r;
}

function status() {
	let c = core.cursor(), out = [], ok = installed(), t = core.now();
	let users = {};
	c.foreach('doorman', 'device', (d) => { if (d.vpn) users[d.vpn] = (users[d.vpn] ?? 0) + 1; });
	c.foreach('doorman', 'vpn', (s) => {
		let id = s['.name'];
		if (!exists(c, id)) return;
		let on = c.get('network', id, 'disabled') != '1';
		let l = ok && on ? live(id) : { handshake: 0, down: 0, up: 0 };
		let server = '';
		c.foreach('network', 'wireguard_' + id, (p) => { if (!length(server) && p.endpoint_host) server = p.endpoint_host; });
		push(out, {
			id, name: s.name ?? id, on, server,
			// WireGuard renews its keys every 2 minutes while it is in use.
			connected: l.handshake > 0 && t - l.handshake < 180,
			last_handshake: l.handshake, down: l.down, up: l.up,
			dns: s.dns ?? '', full: s.full == '1', kill_switch: s.kill == '1',
			devices: users[id] ?? 0, networks: nets_of(c, id),
		});
	});
	return { installed: ok, packages: ['wireguard-tools'], mode: require('doorman.mode').status().mode, profiles: out };
}

// f: { name, conf, kill_switch }
function add(f) {
	f ??= {};
	if (!installed()) return { error: 'WireGuard is not installed on this router', need: 'wireguard-tools' };
	if (require('doorman.mode').behind())
		return { error: 'this router is an access point; the VPN has to run on the main router' };
	let w = parse(f.conf);
	if (w.error) return w;
	let kill = w.full && f.kill_switch !== false;
	let id = null;
	let r = core.apply(CONFIGS, services(), (c) => {
		for (let n = 1; n <= MAX && !id; n++)
			if (!c.get('doorman', iface(n)) && !c.get('network', iface(n))) id = iface(n);
		if (!id) return { error: sprintf('there are already %d VPN profiles', MAX) };
		let n = num(id);
		c.set('network', id, 'interface');
		c.set('network', id, 'proto', 'wireguard');
		c.set('network', id, 'private_key', w.private_key);
		c.set('network', id, 'addresses', w.addresses);
		c.set('network', id, 'ip4table', '' + (1100 + n));
		c.set('network', id, 'ip6table', '' + (1100 + n));
		c.set('network', id, 'delegate', '0');
		if (w.mtu) c.set('network', id, 'mtu', w.mtu);
		let i = 0;
		for (let p in w.peers) {
			let s = id + '_peer' + (++i);
			c.set('network', s, 'wireguard_' + id);
			c.set('network', s, 'public_key', p.public_key);
			if (length(p.preshared_key ?? '')) c.set('network', s, 'preshared_key', p.preshared_key);
			if (length(p.allowed)) c.set('network', s, 'allowed_ips', p.allowed);
			c.set('network', s, 'route_allowed_ips', '1');
			c.set('network', s, 'persistent_keepalive', p.keepalive);
			if (p.host) {
				c.set('network', s, 'endpoint_host', p.host);
				c.set('network', s, 'endpoint_port', p.port);
			}
		}
		write_rules(c, id, kill, w.full);
		c.set('doorman', id, 'vpn');
		c.set('doorman', id, 'name', clean_name(f.name) || 'VPN ' + n);
		c.set('doorman', id, 'full', w.full ? '1' : '0');
		c.set('doorman', id, 'kill', kill ? '1' : '0');
		if (w.dns) c.set('doorman', id, 'dns', w.dns);
		sync_firewall(c);
	});
	if (!r.error) r.id = id;
	return r;
}

// f: { name, on, kill_switch } (missing keys stay as they are)
function set(id, f) {
	f ??= {};
	return core.apply(CONFIGS, services(), (c) => {
		if (!exists(c, id)) return { error: 'no such VPN profile' };
		if ('name' in f) {
			let n = clean_name(f.name);
			if (!length(n)) return { error: 'the profile needs a name' };
			c.set('doorman', id, 'name', n);
		}
		if ('on' in f) {
			if (f.on) c.delete('network', id, 'disabled');
			else c.set('network', id, 'disabled', '1');
		}
		if ('kill_switch' in f) {
			let full = c.get('doorman', id, 'full') == '1';
			if (f.kill_switch && !full)
				return { error: 'this VPN only carries some addresses, so the other ones need the normal internet' };
			c.set('doorman', id, 'kill', f.kill_switch ? '1' : '0');
			write_rules(c, id, !!f.kill_switch, full);
			for (let net, v in net_vpns(c)) if (v.id == id && !v.by_hand) write_net_rules(c, net, id, !!f.kill_switch, full);
		}
		sync_firewall(c);
	});
}

// Remove a profile; its devices go back to the normal internet. Not while a
// whole network uses it: that would go out past the VPN without a word.
function del(id) {
	return core.apply(CONFIGS, services(), (c) => {
		if (num(id) == null || c.get('doorman', id) != 'vpn') return { error: 'no such VPN profile' };
		let nets = nets_of(c, id);
		if (length(nets)) return { error: sprintf('the network %s uses this VPN: pick something else for it first, in Networks', join(', ', nets)) };
		let devs = [];
		c.foreach('doorman', 'device', (d) => { if (d.vpn == id) push(devs, d['.name']); });
		for (let d in devs) c.delete('doorman', d, 'vpn');
		delete_network(c, id);
		c.delete('doorman', id);
		sync_firewall(c);
	});
}

// Doorman is being removed with its settings: take the profiles out too.
function purge() {
	let c = core.cursor(), ids = [];
	c.foreach('doorman', 'vpn', (s) => { if (num(s['.name'])) push(ids, s['.name']); });
	if (!length(ids)) return;
	for (let net, v in net_vpns(c)) if (!v.by_hand) clear_net(c, net);
	for (let id in ids) { delete_network(c, id); c.delete('doorman', id); }
	sync_firewall(c);
	for (let x in CONFIGS) c.commit(x);
	system('/etc/init.d/network reload >/dev/null 2>&1');
}

return { ZONE, MASK, parse, exists, active, names, net_vpns, net_dns, put_net, clear_net, status, add, set, del, purge };
