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

function is_ip(x) { return !!match('' + (x ?? ''), /^([0-9]{1,3}\.){3}[0-9]{1,3}$/); }
function is_name(x) { return !!match('' + (x ?? ''), /^[A-Za-z0-9_]{1,15}$/); }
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
	return { interfaces: out, devices: devices(c), protos: PROTOS, zones: zone_names(c) };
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
		for (let x in d) if (!is_ip(x) && !match(x, /^[0-9a-fA-F:]+$/)) return { error: 'bad DNS server ' + x };
		if (length(d)) { c.set('network', name, 'dns', d); if (proto != 'static') c.set('network', name, 'peerdns', '0'); }
		else { c.delete('network', name, 'dns'); c.delete('network', name, 'peerdns'); }
	}
	if ('username' in f) c.set('network', name, 'username', '' + f.username);
	if ('password' in f && length('' + f.password)) c.set('network', name, 'password', '' + f.password);
	if ('device' in f) {
		if (!match('' + f.device, /^[A-Za-z0-9_.@-]{0,32}$/)) return { error: 'bad device' };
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
		if (!match('' + (dev ?? ''), /^[A-Za-z0-9_.@-]{1,32}$/)) return { error: 'bad device' };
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
			else if (match(f.macaddr, /^([0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}$/)) c.set('network', sec, 'macaddr', lc(f.macaddr));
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

return { list, action, edit, add, del, device_edit };
