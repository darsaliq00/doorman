// Doorman interfaces: list, start, stop, restart, edit, add and delete the
// router's network interfaces (uci "network" interfaces), and edit network
// devices (bridges: ports, MTU, MAC address).
//
// Edits go through core.apply(), so a change that cuts the app off is undone
// by itself after 90 s unless the app confirms it.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PROTOS = ['static', 'dhcp', 'dhcpv6', 'pppoe', 'none'];
const RELOAD = ['/etc/init.d/network reload', '/etc/init.d/firewall reload', '/etc/init.d/dnsmasq reload'];

function ubus_json(path, method, args) {
	return core.parse_json(core.sh(sprintf('ubus call %s %s %s', path, method, core.shq(sprintf('%J', args ?? {})))), null);
}

function is_ip(x) { return !!match('' + (x ?? ''), /^([0-9]{1,3}\.){3}[0-9]{1,3}$/s); }
function is_name(x) { return !!match('' + (x ?? ''), /^[A-Za-z0-9_]{1,15}$/s); }
function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split('' + v, /[ ,]+/); }

function stats(dev) {
	let rd = (k) => +(trim(fs.readfile(sprintf('/sys/class/net/%s/statistics/%s', dev, k)) ?? '0'));
	return dev ? { rx: rd('rx_bytes'), tx: rd('tx_bytes') } : null;
}

// The logical interface the app is talking to the router through.
function app_iface(addr) {
	let d = ubus_json('network.interface', 'dump');
	for (let i in d?.interface ?? [])
		for (let a in i['ipv4-address'] ?? [])
			if (a.address == addr) return i.interface;
	return null;
}

function zones(c) {
	let z = {};
	c.foreach('firewall', 'zone', (s) => {
		for (let n in as_list(s.network)) z[n] = s.name;
	});
	return z;
}

function zone_names(c) {
	let z = [];
	c.foreach('firewall', 'zone', (s) => { if (s.name) push(z, s.name); });
	return z;
}

function devices(c) {
	let st = ubus_json('network.device', 'status') ?? {};
	let cfg = {};
	c.foreach('network', 'device', (s) => { if (s.name) cfg[s.name] = s; });
	let out = [];
	for (let n in sort(keys(st))) {
		let d = st[n];
		if (match(n, /^(lo|ifb|teql|gre|ip6tnl|sit|erspan|ip6gre)/)) continue;
		let s = cfg[n];
		push(out, {
			name: n, type: d.devtype ?? d.type ?? '', up: !!d.up, carrier: !!d.carrier,
			mtu: d.mtu ?? 0, mac: d.macaddr ?? '', speed: d.speed ?? '',
			ports: d['bridge-members'] ?? [], section: s?.['.name'] ?? null,
			configured: s ? { mtu: s.mtu ?? '', macaddr: s.macaddr ?? '', ports: as_list(s.ports) } : null,
			traffic: stats(n),
		});
	}
	return out;
}

function is_dev(x) { return !!match('' + (x ?? ''), /^[A-Za-z0-9_.@-]{1,32}$/s); }
function valid_vid(v) { return match('' + v, /^[0-9]{1,4}$/s) && +v >= 1 && +v <= 4094; }

// "lan1:u*" -> { port: lan1, tagged: false }
function parse_port(p) {
	let m = match(p, /^([^[:cntrl:]:*]+)(:([tu]))?(\*)?$/s);
	return m ? { port: m[1], tagged: m[3] == 't' } : null;
}

function bridge_sections(c) {
	let b = {};
	c.foreach('network', 'device', (s) => { if (s.type == 'bridge' && s.name) b[s.name] = s; });
	return b;
}

function vlans(c) {
	c ??= core.cursor();
	let users = {};
	c.foreach('network', 'interface', (s) => { let d = s.device ?? s.ifname; if (d) users[d] = [...(users[d] ?? []), s['.name']]; });
	let bridge = [], tagged = [];
	c.foreach('network', 'bridge-vlan', (s) => {
		let dev = s.device + '.' + s.vlan;
		push(bridge, { id: s['.name'], bridge: s.device ?? '', vid: +s.vlan, device: dev,
			ports: filter(map(as_list(s.ports), parse_port), (p) => p), interfaces: users[dev] ?? [] });
	});
	c.foreach('network', 'device', (s) => {
		if (s.type != '8021q' && s.type != '8021ad') return;
		let dev = s.name ?? (s.ifname + '.' + s.vid);
		push(tagged, { id: s['.name'], port: s.ifname ?? '', vid: +s.vid, device: dev, qinq: s.type == '8021ad',
			interfaces: users[dev] ?? [] });
	});
	let bridges = [];
	for (let n, s in bridge_sections(c)) push(bridges, { name: n, ports: as_list(s.ports) });
	let ports = filter(map(fs.glob('/sys/class/net/*'), (p) => replace(p, /.*\//, '')),
		(n) => !fs.stat('/sys/class/net/' + n + '/dsa') && !match(n, /^(lo|br-|ifb|teql|gre|ip6|sit|erspan|phy|wlan|tailscale|wg|tun|ppp|bond)/) && !match(n, /\./));
	return { bridge, tagged, bridges, ports: sort(ports) };
}

function list(addr) {
	let c = core.cursor();
	let live = {};
	for (let i in ubus_json('network.interface', 'dump')?.interface ?? []) live[i.interface] = i;
	let zone = zones(c), mine = app_iface(addr);
	let out = [];
	c.foreach('network', 'interface', (s) => {
		let n = s['.name'], l = live[n] ?? {};
		let dev = l.l3_device ?? l.device;
		push(out, {
			name: n, proto: s.proto ?? 'none', up: !!l.up, pending: !!l.pending,
			uptime: l.uptime ?? 0, device: s.device ?? s.ifname ?? '', l3_device: dev ?? '',
			disabled: s.disabled == '1', auto: s.auto != '0',
			ipv4: map(l['ipv4-address'] ?? [], (a) => a.address + '/' + a.mask),
			ipv6: map(l['ipv6-address'] ?? [], (a) => a.address + '/' + a.mask),
			gateway: (filter(l.route ?? [], (r) => r.target == '0.0.0.0')[0])?.nexthop ?? '',
			dns: l['dns-server'] ?? [],
			error: (l.errors ?? [])[0]?.code ?? '',
			zone: zone[n] ?? '',
			config: { ipaddr: s.ipaddr ?? '', netmask: s.netmask ?? '', gateway: s.gateway ?? '',
				dns: as_list(s.dns), username: s.username ?? '', peerdns: s.peerdns != '0' },
			traffic: stats(dev),
			current: n == mine, loopback: n == 'loopback',
		});
	});
	return { interfaces: out, devices: devices(c), protos: PROTOS, zones: zone_names(c), vlans: vlans(c) };
}

function exists(c, name) { return c.get('network', name) == 'interface'; }

// Start / stop / restart. Stopping the interface the app uses is refused.
function action(name, what, addr) {
	let c = core.cursor();
	if (!is_name(name) || !exists(c, name)) return { error: 'no such interface' };
	if (name == 'loopback') return { error: 'the loopback interface is always on' };
	if (what == 'down' && name == app_iface(addr))
		return { error: 'the app is connected through this interface, so stopping it would cut you off' };
	if (what == 'up' || what == 'restart') system(sprintf('ifup %s >/dev/null 2>&1', name));
	else if (what == 'down') system(sprintf('ifdown %s >/dev/null 2>&1', name));
	else return { error: 'action must be up, down or restart' };
	core.event('iface', { name, action: what });
	return { ok: true };
}

function set_fields(c, name, f) {
	if ('proto' in f) {
		if (!(f.proto in PROTOS)) return { error: 'unsupported protocol' };
		c.set('network', name, 'proto', f.proto);
	}
	let proto = c.get('network', name, 'proto');
	for (let k in ['ipaddr', 'netmask', 'gateway']) {
		if (!(k in f)) continue;
		if (f[k] == '' || f[k] == null) { c.delete('network', name, k); continue; }
		if (!is_ip(f[k])) return { error: 'bad ' + k };
		c.set('network', name, k, f[k]);
	}
	if (proto == 'static' && !c.get('network', name, 'ipaddr')) return { error: 'a static interface needs an address' };
	if (proto == 'static' && !c.get('network', name, 'netmask')) c.set('network', name, 'netmask', '255.255.255.0');
	if ('dns' in f) {
		let d = filter(as_list(f.dns), (x) => length(x));
		for (let x in d) if (!is_ip(x) && !match(x, /^[0-9a-fA-F:]+$/s)) return { error: 'bad DNS server ' + x };
		if (length(d)) { c.set('network', name, 'dns', d); if (proto != 'static') c.set('network', name, 'peerdns', '0'); }
		else { c.delete('network', name, 'dns'); c.delete('network', name, 'peerdns'); }
	}
	if ('username' in f) c.set('network', name, 'username', '' + f.username);
	if ('password' in f && length('' + f.password)) c.set('network', name, 'password', '' + f.password);
	if ('device' in f) {
		if (!match('' + f.device, /^[A-Za-z0-9_.@-]{0,32}$/s)) return { error: 'bad device' };
		if (length(f.device)) c.set('network', name, 'device', f.device); else c.delete('network', name, 'device');
	}
	if ('auto' in f) c.set('network', name, 'auto', f.auto ? '1' : '0');
	if ('disabled' in f) c.set('network', name, 'disabled', f.disabled ? '1' : '0');
	return null;
}

function set_zone(c, name, zone) {
	let found = false;
	c.foreach('firewall', 'zone', (s) => {
		let nets = as_list(s.network);
		let has = name in nets;
		if (s.name == zone) { found = true; if (!has) c.set('firewall', s['.name'], 'network', [...nets, name]); }
		else if (has) c.set('firewall', s['.name'], 'network', filter(nets, (x) => x != name));
	});
	return zone == '' || found ? null : { error: 'no such firewall zone' };
}

function edit(name, f, addr) {
	return core.apply(['network', 'firewall'], RELOAD, (c) => {
		if (!is_name(name) || !exists(c, name)) return { error: 'no such interface' };
		if (name == 'loopback') return { error: 'the loopback interface can\'t be changed' };
		if (name == app_iface(addr) && (f.disabled || f.auto === false))
			return { error: 'the app is connected through this interface; it can\'t be turned off from here' };
		let e = set_fields(c, name, f);
		if (e) return e;
		if ('zone' in f) return set_zone(c, name, '' + f.zone);
	});
}

function add(name, f) {
	return core.apply(['network', 'firewall'], RELOAD, (c) => {
		if (!is_name(name)) return { error: 'the name can use letters, digits and _ (up to 15)' };
		if (c.get('network', name)) return { error: 'that name is taken' };
		c.set('network', name, 'interface');
		c.set('network', name, 'proto', 'none');
		let e = set_fields(c, name, f);
		if (e) return e;
		if (f.zone) return set_zone(c, name, '' + f.zone);
	});
}

function del(name, addr) {
	return core.apply(['network', 'firewall', 'dhcp'], RELOAD, (c) => {
		if (!is_name(name) || !exists(c, name)) return { error: 'no such interface' };
		if (name == 'loopback') return { error: 'the loopback interface can\'t be deleted' };
		if (name == app_iface(addr)) return { error: 'the app is connected through this interface, so it can\'t be deleted from here' };
		c.delete('network', name);
		set_zone(c, name, '');
		c.foreach('dhcp', 'dhcp', (s) => { if (s.interface == name) c.delete('dhcp', s['.name']); });
	});
}

// Device settings: MTU, MAC address, bridge ports.
function device_edit(dev, f) {
	return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
		if (!match('' + (dev ?? ''), /^[A-Za-z0-9_.@-]{1,32}$/s)) return { error: 'bad device' };
		let sec = null;
		c.foreach('network', 'device', (s) => { if (s.name == dev) sec = s['.name']; });
		if (!sec) {
			sec = c.add('network', 'device');
			c.set('network', sec, 'name', dev);
		}
		if ('mtu' in f) {
			if (f.mtu == '' || f.mtu == null) c.delete('network', sec, 'mtu');
			else if (+f.mtu >= 576 && +f.mtu <= 9200) c.set('network', sec, 'mtu', '' + int(f.mtu));
			else return { error: 'MTU must be 576-9200' };
		}
		if ('macaddr' in f) {
			if (f.macaddr == '' || f.macaddr == null) c.delete('network', sec, 'macaddr');
			else if (match(f.macaddr, /^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$/s)) c.set('network', sec, 'macaddr', lc(f.macaddr));
			else return { error: 'bad MAC address' };
		}
		if ('ports' in f) {
			if (c.get('network', sec, 'type') != 'bridge') return { error: 'only bridges have ports' };
			let p = filter(as_list(f.ports), (x) => length(x));
			for (let x in p) if (!fs.stat('/sys/class/net/' + x)) return { error: 'no such port ' + x };
			if (!length(p)) return { error: 'a bridge needs at least one port' };
			c.set('network', sec, 'ports', p);
		}
	});
}

// --- VLANs ---
//
// Two kinds, as in LuCI:
//  - bridge VLANs (uci "bridge-vlan"): a VLAN on a bridge such as br-lan, with
//    each port untagged (its normal traffic goes to this VLAN) or tagged
//    (carries this VLAN to a switch or access point that understands VLANs).
//    The VLAN's device is br-lan.<id>, which an interface can use.
//  - tagged devices (uci "device" of type 8021q) on a single port, e.g. wan.10
//    for an ISP that needs a VLAN id.
//
// Turning on the first VLAN of a bridge turns on VLAN filtering for it, after
// which untagged traffic only flows in a VLAN. So the first time, VLAN 1 is
// made with every port untagged, and interfaces on the bridge move to
// <bridge>.1: nothing changes for what is already connected.

function bridge_vlan_section(c, bridge, vid) {
	let sec = null;
	c.foreach('network', 'bridge-vlan', (s) => { if (s.device == bridge && s.vlan == '' + vid) sec = s['.name']; });
	return sec;
}

// The first VLAN on a bridge: keep everything working through VLAN 1.
function start_filtering(c, bridge) {
	let any = false;
	c.foreach('network', 'bridge-vlan', (s) => { if (s.device == bridge) any = true; });
	if (any) return;
	let ports = as_list(bridge_sections(c)[bridge]?.ports);
	let sec = c.add('network', 'bridge-vlan');
	c.set('network', sec, 'device', bridge);
	c.set('network', sec, 'vlan', '1');
	c.set('network', sec, 'ports', map(ports, (p) => p + ':u*'));
	c.foreach('network', 'interface', (s) => {
		if (s.device == bridge) c.set('network', s['.name'], 'device', bridge + '.1');
	});
}

// ports: [{ port, tagged }]. A port is untagged in one VLAN only, so making it
// untagged here takes it out of the others' untagged ports.
function set_bridge_ports(c, sec, bridge, ports) {
	let members = as_list(bridge_sections(c)[bridge]?.ports);
	let list = [];
	for (let p in ports ?? []) {
		if (!(p.port in members)) return { error: p.port + ' is not a port of ' + bridge };
		push(list, p.tagged ? p.port + ':t' : p.port + ':u*');
	}
	c.set('network', sec, 'ports', list);
	for (let p in ports ?? []) {
		if (p.tagged) continue;
		c.foreach('network', 'bridge-vlan', (s) => {
			if (s['.name'] == sec || s.device != bridge) return;
			let keep = filter(as_list(s.ports), (x) => parse_port(x)?.port != p.port || parse_port(x)?.tagged);
			if (length(keep) != length(as_list(s.ports))) c.set('network', s['.name'], 'ports', keep);
		});
	}
	return null;
}

// f: { kind: 'bridge', bridge, vid, ports: [{port, tagged}] }
//  | { kind: 'tagged', port, vid }
// With f.iface (a new interface name) an interface is made on the VLAN too,
// with f.proto / f.ipaddr / f.zone like iface_add.
function vlan_add(f) {
	return core.apply(['network', 'firewall'], RELOAD, (c) => {
		if (!valid_vid(f.vid)) return { error: 'the VLAN id must be 1-4094' };
		let dev;
		if (f.kind == 'bridge') {
			if (!bridge_sections(c)[f.bridge]) return { error: 'no such bridge' };
			if (bridge_vlan_section(c, f.bridge, f.vid)) return { error: 'that VLAN already exists on ' + f.bridge };
			start_filtering(c, f.bridge);
			let sec = bridge_vlan_section(c, f.bridge, f.vid);
			if (!sec) {
				sec = c.add('network', 'bridge-vlan');
				c.set('network', sec, 'device', f.bridge);
				c.set('network', sec, 'vlan', '' + int(f.vid));
			}
			let e = set_bridge_ports(c, sec, f.bridge, f.ports);
			if (e) return e;
			dev = f.bridge + '.' + int(f.vid);
		} else if (f.kind == 'tagged') {
			if (!is_dev(f.port) || !fs.stat('/sys/class/net/' + f.port)) return { error: 'no such port' };
			dev = f.port + '.' + int(f.vid);
			let taken = false;
			c.foreach('network', 'device', (s) => { if (s.name == dev) taken = true; });
			if (taken) return { error: dev + ' already exists' };
			let sec = c.add('network', 'device');
			c.set('network', sec, 'type', '8021q');
			c.set('network', sec, 'ifname', f.port);
			c.set('network', sec, 'vid', '' + int(f.vid));
			c.set('network', sec, 'name', dev);
		} else return { error: 'kind must be bridge or tagged' };
		if (f.iface) {
			if (!is_name(f.iface)) return { error: 'the interface name can use letters, digits and _ (up to 15)' };
			if (c.get('network', f.iface)) return { error: 'that interface name is taken' };
			c.set('network', f.iface, 'interface');
			c.set('network', f.iface, 'proto', 'none');
			let e = set_fields(c, f.iface, { ...(f.set ?? {}), device: dev });
			if (e) return e;
			if (f.set?.zone) return set_zone(c, f.iface, '' + f.set.zone);
		}
	});
}

// Change the ports of a bridge VLAN.
function vlan_edit(id, f) {
	return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
		if (c.get('network', id) != 'bridge-vlan') return { error: 'no such VLAN' };
		return set_bridge_ports(c, id, c.get('network', id, 'device'), f.ports);
	});
}

// Delete a VLAN; interfaces on it lose their device. The VLAN the app is
// connected through is refused, except when it is the bridge's last VLAN:
// then VLAN filtering goes off and its interfaces go back on the bridge.
function vlan_del(id, addr) {
	return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
		let t = c.get('network', id);
		let dev;
		if (t == 'bridge-vlan') dev = c.get('network', id, 'device') + '.' + c.get('network', id, 'vlan');
		else if (t == 'device' && match(c.get('network', id, 'type') ?? '', /^8021/)) dev = c.get('network', id, 'name');
		else return { error: 'no such VLAN' };
		if (t == 'bridge-vlan') {
			let bridge = c.get('network', id, 'device'), others = 0;
			c.foreach('network', 'bridge-vlan', (s) => { if (s.device == bridge && s['.name'] != id) others++; });
			if (!others) c.foreach('network', 'interface', (s) => {
				if (index(s.device ?? '', bridge + '.') == 0) c.set('network', s['.name'], 'device', bridge);
			});
			// Its untagged ports, if in no other VLAN now, go back to VLAN 1.
			let one = bridge_vlan_section(c, bridge, 1);
			if (others && one && one != id) {
				let inuse = {};
				c.foreach('network', 'bridge-vlan', (s) => {
					if (s.device == bridge && s['.name'] != id) for (let p in as_list(s.ports)) inuse[parse_port(p)?.port] = true;
				});
				let back = filter(map(as_list(c.get('network', id, 'ports')), parse_port), (p) => p && !p.tagged && !inuse[p.port]);
				if (length(back)) c.set('network', one, 'ports', [...as_list(c.get('network', one, 'ports')), ...map(back, (p) => p.port + ':u*')]);
			}
		}
		let mine = app_iface(addr), uses = [];
		c.foreach('network', 'interface', (s) => { if ((s.device ?? s.ifname) == dev) push(uses, s['.name']); });
		if (mine in uses) return { error: 'the app is connected through this VLAN, so it can\'t be deleted from here' };
		for (let u in uses) c.delete('network', u, 'device');
		c.delete('network', id);
	});
}

return { list, action, edit, add, del, device_edit, vlans, vlan_add, vlan_edit, vlan_del,
	// for networks.uc (inside its own core.apply)
	start_filtering, set_bridge_ports, bridge_vlan_section, app_iface };
