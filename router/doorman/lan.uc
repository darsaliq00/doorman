// Doorman LAN: router address, DHCP range, fixed addresses, port forwarding.
'use strict';

let core = require('doorman.core');

function is_ip(x) {
	let m = match('' + x, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/);
	return m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

function is_port(x) { return match('' + x, /^[0-9]{1,5}(-[0-9]{1,5})?$/); }

function get() {
	let c = core.cursor();
	let hosts = [], fwds = [];
	c.foreach('dhcp', 'host', (s) => push(hosts, {
		id: s['.name'], name: s.name ?? '',
		mac: lc(type(s.mac) == 'array' ? join(' ', s.mac) : (s.mac ?? '')), ip: s.ip ?? '',
	}));
	c.foreach('firewall', 'redirect', (s) => {
		if ((s.target ?? 'DNAT') != 'DNAT') return;
		push(fwds, {
			id: s['.name'], name: s.name ?? '', proto: s.proto ?? 'tcp udp',
			ext_port: s.src_dport ?? '', ip: s.dest_ip ?? '', port: s.dest_port ?? s.src_dport ?? '',
			enabled: s.enabled != '0',
		});
	});
	// ipaddr may be "a.b.c.d" + netmask, or a list of "a.b.c.d/nn".
	let ip = c.get('network', 'lan', 'ipaddr') ?? '';
	if (type(ip) == 'array') ip = ip[0] ?? '';
	let mask = c.get('network', 'lan', 'netmask') ?? '';
	let cidr = match(ip, /^([0-9.]+)\/([0-9]+)$/);
	if (cidr) {
		ip = cidr[1];
		let bits = +cidr[2], m = [];
		for (let i = 0; i < 4; i++) { let b = min(max(bits - i * 8, 0), 8); push(m, 256 - (1 << (8 - b))); }
		mask = join('.', map(m, (x) => x == 256 ? 0 : x));
	}
	return {
		ipaddr: ip,
		netmask: mask,
		dhcp: {
			start: +(c.get('dhcp', 'lan', 'start') ?? 100),
			limit: +(c.get('dhcp', 'lan', 'limit') ?? 150),
			leasetime: c.get('dhcp', 'lan', 'leasetime') ?? '12h',
			enabled: c.get('dhcp', 'lan', 'ignore') != '1',
		},
		fixed: hosts,
		forwards: fwds,
	};
}

// Router address / DHCP range. Changing the address can cut the app's LAN
// path, so this always goes through the automatic undo.
function set(f) {
	return core.apply(['network', 'dhcp'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload'], (c) => {
		if ('ipaddr' in f) { if (!is_ip(f.ipaddr)) return { error: 'bad address' }; c.set('network', 'lan', 'ipaddr', f.ipaddr); }
		if ('netmask' in f) { if (!is_ip(f.netmask)) return { error: 'bad netmask' }; c.set('network', 'lan', 'netmask', f.netmask); }
		if ('start' in f) c.set('dhcp', 'lan', 'start', '' + int(f.start));
		if ('limit' in f) c.set('dhcp', 'lan', 'limit', '' + int(f.limit));
		if ('leasetime' in f) {
			if (!match('' + f.leasetime, /^[0-9]+[mhd]?$/)) return { error: 'bad lease time' };
			c.set('dhcp', 'lan', 'leasetime', f.leasetime);
		}
	});
}

function fixed_add(f) {
	let mac = lc(trim('' + (f.mac ?? '')));
	if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/) || !is_ip(f.ip)) return { error: 'bad mac or address' };
	let c = core.cursor();
	let id = 'fix_' + replace(mac, /:/g, '');
	c.set('dhcp', id, 'host');
	c.set('dhcp', id, 'mac', mac);
	c.set('dhcp', id, 'ip', f.ip);
	if (f.name) c.set('dhcp', id, 'name', replace('' + f.name, /[^A-Za-z0-9-]/g, '-'));
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq reload >/dev/null 2>&1');
	core.bump();
	return { ok: true };
}

function fixed_del(id) {
	let c = core.cursor();
	if (c.get('dhcp', id) != 'host') return { error: 'not found' };
	c.delete('dhcp', id);
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq reload >/dev/null 2>&1');
	core.bump();
	return { ok: true };
}

function forward_add(f) {
	if (!is_port(f.ext_port) || !is_ip(f.ip) || (f.port && !is_port(f.port))) return { error: 'bad port or address' };
	let proto = f.proto in ['tcp', 'udp', 'tcp udp'] ? f.proto : 'tcp udp';
	let c = core.cursor();
	let id = 'fwd_' + replace('' + f.ext_port, /-/g, '_') + '_' + replace(proto, / /g, '');
	c.set('firewall', id, 'redirect');
	c.set('firewall', id, 'name', substr(replace('' + (f.name ?? 'Forward-' + f.ext_port), /[^A-Za-z0-9 _-]/g, ''), 0, 40));
	c.set('firewall', id, 'target', 'DNAT');
	c.set('firewall', id, 'src', 'wan');
	c.set('firewall', id, 'dest', 'lan');
	c.set('firewall', id, 'proto', proto);
	c.set('firewall', id, 'src_dport', '' + f.ext_port);
	c.set('firewall', id, 'dest_ip', f.ip);
	c.set('firewall', id, 'dest_port', '' + (f.port || f.ext_port));
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	core.event('port_forward', { added: f.ext_port, to: f.ip });
	return { ok: true };
}

function forward_set(id, f) {
	let c = core.cursor();
	if (c.get('firewall', id) != 'redirect') return { error: 'not found' };
	if ('enabled' in f) c.set('firewall', id, 'enabled', f.enabled ? '1' : '0');
	// Edit: any of name, ports, device address, protocol.
	if ('ext_port' in f || 'ip' in f || 'port' in f) {
		let ext = f.ext_port ?? c.get('firewall', id, 'src_dport'), ip = f.ip ?? c.get('firewall', id, 'dest_ip');
		if (!is_port(ext) || !is_ip(ip) || (f.port && !is_port(f.port))) return { error: 'bad port or address' };
		c.set('firewall', id, 'src_dport', '' + ext);
		c.set('firewall', id, 'dest_ip', ip);
		c.set('firewall', id, 'dest_port', '' + (f.port || ext));
	}
	if ('proto' in f) c.set('firewall', id, 'proto', f.proto in ['tcp', 'udp', 'tcp udp'] ? f.proto : 'tcp udp');
	if ('name' in f) c.set('firewall', id, 'name', substr(replace('' + f.name, /[^A-Za-z0-9 _-]/g, ''), 0, 40));
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	core.bump();
	return { ok: true };
}

function forward_del(id) {
	let c = core.cursor();
	if (c.get('firewall', id) != 'redirect') return { error: 'not found' };
	c.delete('firewall', id);
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	core.bump();
	return { ok: true };
}

return { get, set, fixed_add, fixed_del, forward_add, forward_set, forward_del };
