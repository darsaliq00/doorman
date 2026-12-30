// Doorman LAN: router address, DHCP range, fixed addresses, port forwarding.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

function is_ip(x) {
	let m = match('' + x, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/s);
	return m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

function is_port(x) { return match('' + x, /^[0-9]{1,5}(-[0-9]{1,5})?$/s); }

function get() {
	let c = core.cursor();
	let hosts = [], fwds = [];
	c.foreach('dhcp', 'host', (s) => push(hosts, {
		id: s['.name'], name: s.name ?? '',
		mac: lc(type(s.mac) == 'array' ? join(' ', s.mac) : (s.mac ?? '')), ip: s.ip ?? '',
	}));
	let open = require('doorman.openport').all();
	c.foreach('firewall', 'redirect', (s) => {
		if ((s.target ?? 'DNAT') != 'DNAT') return;
		push(fwds, {
			id: s['.name'], name: s.name ?? '', proto: s.proto ?? 'tcp udp',
			ext_port: s.src_dport ?? '', ip: s.dest_ip ?? '', port: s.dest_port ?? s.src_dport ?? '',
			enabled: s.enabled != '0', until: s.enabled != '0' ? (open[s['.name']] ?? 0) : 0,
		});
	});
	// ipaddr may be "a.b.c.d" + netmask, or a list of "a.b.c.d/nn".
	let ip = c.get('network', 'lan', 'ipaddr') ?? '';
	if (type(ip) == 'array') ip = ip[0] ?? '';
	let mask = c.get('network', 'lan', 'netmask') ?? '';
	let cidr = match(ip, /^([0-9.]+)\/([0-9]+)$/s);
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
		forwards: fwds, open_for: true,       // a forward can close by itself (openport.uc)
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
			if (!match('' + f.leasetime, /^[0-9]+[mhd]?$/s)) return { error: 'bad lease time' };
			c.set('dhcp', 'lan', 'leasetime', f.leasetime);
		}
	});
}

// The MACs of a fixed address entry (option or list, any letter case).
function host_macs(s) {
	let out = [];
	for (let x in (type(s.mac) == 'array' ? s.mac : [s.mac ?? '']))
		for (let m in split(trim(lc('' + x)), /[ ,]+/)) if (length(m)) push(out, m);
	return out;
}

// Two entries with the same address stop dnsmasq from starting, which leaves
// every device without an address and DNS. Would the config just written load?
function dnsmasq_problem() {
	for (let f in fs.glob('/var/etc/dnsmasq.conf.*')) {
		let out = core.sh('dnsmasq --test -C ' + core.shq(f) + ' 2>&1; echo "rc=$?"');
		if (!match(out, /rc=0\s*$/)) return trim(replace(out, /rc=[0-9]+\s*$/, ''));
	}
	return null;
}

// Write the DHCP changes of cursor c; put the old file back if dnsmasq
// refuses the result.
function commit_dhcp(c) {
	let was_ok = !dnsmasq_problem();
	let old = fs.readfile('/etc/config/dhcp');
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq reload >/dev/null 2>&1');
	let bad = was_ok ? dnsmasq_problem() : null;
	if (bad && old != null) {
		fs.writefile('/etc/config/dhcp', old);
		system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
		return { error: 'the router\'s DHCP server refused this, so it was undone: ' + substr(bad, 0, 160) };
	}
	core.bump();
	return { ok: true };
}

function fixed_add(f) {
	let mac = lc(trim('' + (f.mac ?? '')));
	if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s) || !is_ip(f.ip)) return { error: 'bad mac or address' };
	let c = core.cursor();
	let own = [], taken = null;
	c.foreach('dhcp', 'host', (s) => {
		if (mac in host_macs(s)) push(own, s);
		else if (s.ip == f.ip) taken = s;
	});
	if (taken) return { error: sprintf('%s is already the fixed address of %s', f.ip, taken.name || join(' ', host_macs(taken)) || 'another device') };
	// A device that already has an entry (made here or in LuCI) keeps it.
	let new_id = 'fix_' + replace(mac, /:/g, '');
	let use = filter(own, (s) => s.ip == f.ip)[0] ?? filter(own, (s) => s['.name'] != new_id)[0] ?? own[0];
	let id = use?.['.name'] ?? new_id;
	if (!use) {
		c.set('dhcp', id, 'host');
		c.set('dhcp', id, 'mac', mac);
	}
	c.set('dhcp', id, 'ip', f.ip);
	if (f.name && !use?.name) c.set('dhcp', id, 'name', replace('' + f.name, /[^A-Za-z0-9-]/g, '-'));
	if (id != new_id && c.get('dhcp', new_id) == 'host') c.delete('dhcp', new_id);
	return commit_dhcp(c);
}

// Versions before 3.7 could add a second entry for an address that already
// had one. Remove such extra entries of Doorman's; returns how many.
function fixed_repair() {
	let c = core.cursor(), by_ip = {}, drop = [];
	c.foreach('dhcp', 'host', (s) => { if (is_ip(s.ip ?? '')) push(by_ip[s.ip] ??= [], s['.name']); });
	for (let ip, ids in by_ip) {
		if (length(ids) < 2) continue;
		let ours = filter(ids, (x) => match(x, /^fix_[0-9a-f]{12}$/s));
		push(drop, ...(length(ours) == length(ids) ? slice(ours, 1) : ours));
	}
	if (!length(drop)) return 0;
	for (let id in drop) c.delete('dhcp', id);
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
	return length(drop);
}

// A device has a new MAC: its fixed address goes along. Returns { ip } if it
// had one, or { error }.
function fixed_move(from, to) {
	let c = core.cursor(), own = [], has = false;
	c.foreach('dhcp', 'host', (s) => {
		let macs = host_macs(s);
		if (to in macs) has = true;
		else if (from in macs) push(own, { id: s['.name'], ip: s.ip, list: type(s.mac) == 'array', macs });
	});
	if (has || !length(own)) return {};
	for (let o in own) {
		let macs = map(o.macs, (m) => m == from ? to : m);
		c.set('dhcp', o.id, 'mac', o.list ? macs : join(' ', macs));
	}
	let r = commit_dhcp(c);
	return r.error ? r : { ip: own[0].ip };
}

function fixed_del(id) {
	let c = core.cursor();
	if (c.get('dhcp', id) != 'host') return { error: 'not found' };
	c.delete('dhcp', id);
	return commit_dhcp(c);
}

function forward_add(f) {
	if (!is_port(f.ext_port) || !is_ip(f.ip) || (f.port && !is_port(f.port))) return { error: 'bad port or address' };
	let P = require('doorman.openport'), hours = P.hours(f.hours);
	if (hours === false) return { error: 'give the hours, 1 to 168' };
	let proto = f.proto in ['tcp', 'udp', 'tcp udp'] ? f.proto : 'tcp udp';
	let c = core.cursor();
	let id = 'fwd_' + replace('' + f.ext_port, /-/g, '_') + '_' + replace(proto, / /g, '');
	// Noted first: a port that was meant for an hour must never stay open.
	P.note(id, hours);
	c.delete('firewall', id);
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
	core.event('port_forward', { added: f.ext_port, to: f.ip, ...(hours ? { hours } : {}) });
	return { ok: true };
}

function forward_set(id, f) {
	let c = core.cursor();
	if (c.get('firewall', id) != 'redirect') return { error: 'not found' };
	// hours: open it for so long, 0 for always. Turning it on or off by hand ends a time.
	let P = require('doorman.openport'), hours = P.hours(f.hours), old = null;
	if (hours === false) return { error: 'give the hours, 1 to 168' };
	if ('hours' in f) f = { ...f, enabled: true };
	if ('enabled' in f) {
		if (!f.enabled) old = [c.get('firewall', id, 'proto'), c.get('firewall', id, 'src_dport')];
		c.set('firewall', id, 'enabled', f.enabled ? '1' : '0');
	}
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
	if ('enabled' in f) P.note(id, f.enabled ? hours : null);
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	if (old) P.cut(...old);
	core.bump();
	return { ok: true };
}

function forward_del(id) {
	let c = core.cursor();
	if (c.get('firewall', id) != 'redirect') return { error: 'not found' };
	let P = require('doorman.openport'), old = [c.get('firewall', id, 'proto'), c.get('firewall', id, 'src_dport')];
	c.delete('firewall', id);
	c.commit('firewall');
	P.note(id, null);
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	P.cut(...old);
	core.bump();
	return { ok: true };
}

return { get, set, fixed_add, fixed_del, fixed_move, fixed_repair, forward_add, forward_set, forward_del };
