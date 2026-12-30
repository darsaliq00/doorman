// Doorman networks: separate home networks (IoT, cameras, kids, work...) with
// access rules between them, built from OpenWrt's interfaces, VLANs, WiFi
// networks and firewall zones.
//
// A network here is an interface with a firewall zone of the same name
// (lan, guest, and the ones made here; never wan or tailscale). Its access:
//   internet  forwarding <zone> -> wan
//   reach     forwardings <zone> -> other networks (e.g. iot can't reach lan,
//             lan can reach iot)
//   router    the zone may open the router itself (LuCI, SSH, the app's API).
//             Off: only DHCP and DNS are allowed.
// Wired devices join a network through switch ports (a VLAN on the LAN
// bridge); WiFi devices through a WiFi network (SSID) attached to it.
// Every change goes through core.apply() (undone after 90 s unless the app
// confirms).
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let ifaces = require('doorman.ifaces');

const NOT_NETWORKS = ['wan', 'wan6', 'tailscale', 'loopback'];
const RELOAD = ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', 'wifi reload'];

function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split('' + v, /[ ,]+/); }
function is_name(x) { return !!match('' + (x ?? ''), /^[a-z][a-z0-9_]{1,11}$/s); }

function zone_of(c, net) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (!z && (net in as_list(s.network))) z = s; });
	return z;
}
function zone_by_name(c, name) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (s.name == name) z = s; });
	return z;
}
function forwards(c) {
	let out = [];
	c.foreach('firewall', 'forwarding', (s) => push(out, { id: s['.name'], src: s.src, dest: s.dest }));
	return out;
}
function wan_zone(c) { return zone_of(c, 'wan')?.name ?? 'wan'; }

function lan_ip(c, net) {
	let ip = c.get('network', net, 'ipaddr') ?? '';
	if (type(ip) == 'array') ip = ip[0] ?? '';
	return replace(ip, /\/.*/, '');
}

function list() {
	let c = core.cursor(), out = [];
	let fw = forwards(c), wz = wan_zone(c);
	let nets = [];
	c.foreach('network', 'interface', (s) => {
		let n = s['.name'];
		if (n in NOT_NETWORKS) return;
		let z = zone_of(c, n);
		if (!z || z.name == wz || z.name == 'dmvpn') return;
		push(nets, { name: n, zone: z.name, z });
	});
	let names = map(nets, (x) => x.zone), vpn = require('doorman.vpn'), through = vpn.net_vpns(c), vpns = vpn.names(c);
	for (let x in nets) {
		let ssids = [];
		c.foreach('wireless', 'wifi-iface', (w) => {
			if ((w.mode ?? 'ap') == 'ap' && (x.name in as_list(w.network))) push(ssids, { id: w['.name'], ssid: w.ssid ?? '', enabled: w.disabled != '1' });
		});
		let dev = c.get('network', x.name, 'device') ?? '';
		let vlan = match(dev, /\.([0-9]+)$/);
		push(out, {
			name: x.name, zone: x.zone, device: dev, vlan: vlan ? +vlan[1] : null,
			address: lan_ip(c, x.name), proto: c.get('network', x.name, 'proto') ?? '',
			dhcp: c.get('dhcp', x.name) == 'dhcp' && c.get('dhcp', x.name, 'ignore') != '1',
			ssids,
			main: x.name == 'lan',
			made_here: c.get('doorman', 'net_' + x.name) == 'network',
			// The VPN profile all of it uses, or null for the normal internet.
			vpn: through[x.name]?.id ?? null, vpn_by_hand: !!through[x.name]?.by_hand,
			access: {
				internet: length(filter(fw, (f) => f.src == x.zone && f.dest == wz)) > 0,
				router: (x.z.input ?? 'REJECT') == 'ACCEPT',
				reach: filter(names, (o) => o != x.zone && length(filter(fw, (f) => f.src == x.zone && f.dest == o)) > 0),
			},
		});
	}
	return { networks: out, vpns: map(sort(keys(vpns)), (id) => ({ id, name: vpns[id], on: c.get('network', id, 'disabled') != '1' })) };
}

// Allow DHCP and DNS from a zone whose access to the router is off.
function ensure_dhcp_dns_rule(c, zone, on) {
	let id = 'dm_' + zone + '_dhcpdns';
	if (on) {
		c.set('firewall', id, 'rule');
		c.set('firewall', id, 'name', 'Doorman-' + zone + '-DHCP-DNS');
		c.set('firewall', id, 'src', zone);
		c.set('firewall', id, 'proto', 'tcp udp');
		c.set('firewall', id, 'dest_port', '53 67 68 547');
		c.set('firewall', id, 'target', 'ACCEPT');
	} else c.delete('firewall', id);
}

function set_forward(c, src, dest, on) {
	let have = filter(forwards(c), (f) => f.src == src && f.dest == dest);
	if (on && !length(have)) {
		let id = c.add('firewall', 'forwarding');
		c.set('firewall', id, 'src', src);
		c.set('firewall', id, 'dest', dest);
	} else if (!on) for (let f in have) c.delete('firewall', f.id);
}

// a: { internet, router, reach: [zone, ...] } (missing keys stay as they are)
function apply_access(c, zone, a, others) {
	let z = zone_by_name(c, zone);
	if (!z) return { error: 'no such network' };
	if ('internet' in a) {
		set_forward(c, zone, wan_zone(c), !!a.internet);
		// Its devices may use a VPN profile too (vpn.uc).
		if (!a.internet || zone_by_name(c, 'dmvpn')) set_forward(c, zone, 'dmvpn', !!a.internet);
	}
	if ('reach' in a) for (let o in others) if (o != zone) set_forward(c, zone, o, o in a.reach);
	if ('router' in a) {
		c.set('firewall', z['.name'], 'input', a.router ? 'ACCEPT' : 'REJECT');
		ensure_dhcp_dns_rule(c, zone, !a.router);
	}
	return null;
}

function set_access(name, a, addr) {
	a ??= {};
	return core.apply(['firewall'], ['/etc/init.d/firewall reload'], (c) => {
		let z = zone_of(c, name);
		if (!z || name in NOT_NETWORKS) return { error: 'no such network' };
		// The app's own network keeps access to the router.
		if (a.router === false && name == ifaces.app_iface(addr))
			return { error: 'the app reaches the router through this network, so its access to the router stays on' };
		let others = map(list().networks, (x) => x.zone);
		return apply_access(c, z.name, a, others);
	});
}

// A free 192.168.x.0/24.
function free_subnet(c) {
	let used = {};
	c.foreach('network', 'interface', (s) => {
		for (let ip in as_list(s.ipaddr)) { let m = match(ip, /^192\.168\.([0-9]+)\./); if (m) used[m[1]] = true; }
	});
	for (let x = 20; x < 250; x += 10) if (!used['' + x]) return x;
	return null;
}

// Make a network, inside somebody's core.apply(). Returns an error or null.
// f: { name, ports: [{port, tagged}], vid, ssid, key, preset: internet|isolated|trusted, watch }
//   watch     the main network can reach it, whatever the preset
//   internet  internet only (no other networks, not the router)  e.g. IoT, guests
//   isolated  nothing but DHCP/DNS (cameras that must not phone home)
//   trusted   internet + the main network can reach it and it can reach back
function create(c, f) {
	let name = lc(trim('' + (f.name ?? '')));
	if (!is_name(name)) return { error: 'name: 2-12 lowercase letters, digits or _, starting with a letter' };
	let ports = f.ports ?? [];
	let ssid = trim('' + (f.ssid ?? ''));
	if (length(ssid) && (length(ssid) > 32 || length('' + (f.key ?? '')) < 8 || length('' + f.key) > 63))
		return { error: 'WiFi name 1-32 characters and password 8-63 characters' };
	let preset = f.preset in ['internet', 'isolated', 'trusted'] ? f.preset : 'internet';
	if (c.get('network', name) || zone_by_name(c, name)) return { error: 'that name is taken' };
	let x = free_subnet(c);
	if (x == null) return { error: 'no free 192.168.x.0/24 network left' };
	let dev;
	if (length(ports)) {
		// Wired ports: a VLAN on the LAN bridge.
		let vid = +(f.vid ?? x);
		if (vid < 2 || vid > 4094) return { error: 'VLAN id must be 2-4094' };
		let bridge = replace(c.get('network', 'lan', 'device') ?? 'br-lan', /\.[0-9]+$/, '');
		if (ifaces.bridge_vlan_section(c, bridge, vid)) return { error: 'VLAN ' + vid + ' already exists' };
		ifaces.start_filtering(c, bridge);
		let sec = c.add('network', 'bridge-vlan');
		c.set('network', sec, 'device', bridge);
		c.set('network', sec, 'vlan', '' + vid);
		let e = ifaces.set_bridge_ports(c, sec, bridge, ports);
		if (e) return e;
		dev = bridge + '.' + vid;
	} else {
		// WiFi only: a bridge of its own.
		let b = 'br-' + name;
		c.set('network', 'dmbr_' + name, 'device');
		c.set('network', 'dmbr_' + name, 'type', 'bridge');
		c.set('network', 'dmbr_' + name, 'name', b);
		c.set('network', 'dmbr_' + name, 'bridge_empty', '1');
		dev = b;
	}
	c.set('network', name, 'interface');
	c.set('network', name, 'proto', 'static');
	c.set('network', name, 'device', dev);
	c.set('network', name, 'ipaddr', sprintf('192.168.%d.1', x));
	c.set('network', name, 'netmask', '255.255.255.0');

	c.set('dhcp', name, 'dhcp');
	c.set('dhcp', name, 'interface', name);
	c.set('dhcp', name, 'start', '100');
	c.set('dhcp', name, 'limit', '150');
	c.set('dhcp', name, 'leasetime', '12h');

	let zid = 'dmz_' + name;
	c.set('firewall', zid, 'zone');
	c.set('firewall', zid, 'name', name);
	c.set('firewall', zid, 'network', [name]);
	c.set('firewall', zid, 'input', 'REJECT');
	c.set('firewall', zid, 'output', 'ACCEPT');
	c.set('firewall', zid, 'forward', 'REJECT');

	if (length(ssid)) c.foreach('wireless', 'wifi-device', (r) => {
		let id = 'dmw_' + name + '_' + r['.name'];
		c.set('wireless', id, 'wifi-iface');
		c.set('wireless', id, 'device', r['.name']);
		c.set('wireless', id, 'mode', 'ap');
		c.set('wireless', id, 'network', name);
		c.set('wireless', id, 'ssid', ssid);
		c.set('wireless', id, 'encryption', 'sae-mixed');
		c.set('wireless', id, 'key', '' + f.key);
	});

	c.set('doorman', 'net_' + name, 'network');
	c.set('doorman', 'net_' + name, 'preset', preset);

	let others = map(list().networks, (n) => n.zone);
	let main = zone_of(c, 'lan')?.name ?? 'lan';
	let a = preset == 'trusted' ? { internet: true, router: true, reach: [main] }
		: preset == 'isolated' ? { internet: false, router: false, reach: [] }
		: { internet: true, router: false, reach: [] };
	let e = apply_access(c, name, a, others);
	if (e) return e;
	if (preset == 'trusted' || f.watch) set_forward(c, main, name, true);
	return null;
}

// f.vpn: a VPN profile for all of it.
function add(f, addr) {
	f ??= {};
	return core.apply(['network', 'dhcp', 'firewall', 'wireless', 'doorman'], f.vpn ? [...RELOAD, '/usr/bin/doorman apply'] : RELOAD, (c) => {
		if (f.vpn && f.preset != null && f.preset != 'internet') return { error: 'a network that uses a VPN reaches the internet and nothing else' };
		let e = create(c, f);
		return e ?? (f.vpn ? require('doorman.vpn').put_net(c, lc(trim('' + f.name)), f.vpn) : null);
	});
}

// "192.168.20.1", "255.255.255.0" -> "192.168.20.0/24"; null when it's no address.
function subnet(ip, mask) {
	let a = iptoarr(ip), m = iptoarr(mask), bits = 0;
	if (length(a) != 4 || length(m) != 4) return null;
	for (let i = 0; i < 4; i++) { a[i] &= m[i]; for (let b = 128; b; b >>= 1) if (m[i] & b) bits++; }
	return join('.', a) + '/' + bits;
}

// Send a whole network through a VPN profile, or (id null) not any more.
function set_vpn(name, id) {
	let now = core.cursor(), net = filter(list().networks, (n) => n.name == name)[0], ip = '' + (net?.address ?? '');
	if (!net) return { error: 'no such network' };
	if (net.main) return { error: 'the main network stays on the normal internet; pick single devices for the VPN instead' };
	if (id && !net.access.internet) return { error: 'this network may not reach the internet: allow that first' };
	let mask = now.get('network', name, 'netmask') ?? '255.255.255.0';
	// Connections that are open would go on past the VPN.
	let all = subnet(ip, mask), cut = all ? ['conntrack -D -s ' + all] : [];
	return core.apply(['network', 'dhcp', 'firewall', 'doorman'],
		['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', '/usr/bin/doorman apply', ...cut], (c) => {
			let e = require('doorman.vpn').put_net(c, name, id || null);
			if (e) return e;
			if (id) set_forward(c, net.zone, 'dmvpn', true);
		});
}

// Remove a network made here (or any but lan / the app's own network).
function del(name, addr) {
	return core.apply(['network', 'dhcp', 'firewall', 'wireless', 'doorman'], RELOAD, (c) => {
		if (name in [...NOT_NETWORKS, 'lan'] || c.get('network', name) != 'interface') return { error: 'this network can\'t be removed here' };
		if (name == ifaces.app_iface(addr)) return { error: 'the app reaches the router through this network' };
		let dev = c.get('network', name, 'device') ?? '';
		let z = zone_of(c, name);
		let zone = z?.name;
		require('doorman.vpn').clear_net(c, name);
		c.delete('network', name);
		// Casting to it (cast.uc) ends with it.
		let cast = filter(as_list(c.get('doorman', 'cast', 'network')), (n) => n != name);
		if (length(cast)) c.set('doorman', 'cast', 'network', cast); else if (c.get('doorman', 'cast')) c.delete('doorman', 'cast', 'network');
		if (c.get('dhcp', name) == 'dhcp') c.delete('dhcp', name);
		c.foreach('dhcp', 'dhcp', (s) => { if (s.interface == name) c.delete('dhcp', s['.name']); });
		if (zone) {
			let nets = filter(as_list(z.network), (n) => n != name);
			if (length(nets)) c.set('firewall', z['.name'], 'network', nets);
			else {
				c.delete('firewall', z['.name']);
				for (let f in forwards(c)) if (f.src == zone || f.dest == zone) c.delete('firewall', f.id);
				c.foreach('firewall', 'rule', (r) => { if (r.src == zone || r.dest == zone) c.delete('firewall', r['.name']); });
			}
		}
		c.foreach('wireless', 'wifi-iface', (w) => {
			if (!(name in as_list(w.network))) return;
			let rest = filter(as_list(w.network), (n) => n != name);
			if (length(rest)) c.set('wireless', w['.name'], 'network', rest); else c.delete('wireless', w['.name']);
		});
		// Its own bridge, or its VLAN on the LAN bridge.
		c.foreach('network', 'device', (s) => { if (s.name == dev && s.type == 'bridge' && index(s['.name'], 'dmbr_') == 0) c.delete('network', s['.name']); });
		let m = match(dev, /^(.+)\.([0-9]+)$/s);
		if (m) {
			let sec = ifaces.bridge_vlan_section(c, m[1], +m[2]);
			if (sec) {
				// Its untagged ports, if in no other VLAN now, go back to VLAN 1.
				let one = ifaces.bridge_vlan_section(c, m[1], 1), inuse = {};
				c.foreach('network', 'bridge-vlan', (s) => {
					if (s.device == m[1] && s['.name'] != sec) for (let p in as_list(s.ports)) inuse[replace(p, /[:*].*$/, '')] = true;
				});
				let back = filter(as_list(c.get('network', sec, 'ports')), (p) => !match(p, /:t/) && !inuse[replace(p, /[:*].*$/, '')]);
				if (one && length(back))
					c.set('network', one, 'ports', [...as_list(c.get('network', one, 'ports')), ...map(back, (p) => replace(p, /[:*].*$/, '') + ':u*')]);
				c.delete('network', sec);
			}
		}
		c.delete('doorman', 'net_' + name);
	});
}

return { list, set_access, set_vpn, create, add, del };
