// Doorman ports: the sockets on the back of a router or switch. What is
// plugged in where, how fast each link is, whether a cable is bad, and
// settings per port.
//
// Two kinds of hardware:
//   dsa        every port is a network device of its own (lan1, lan2, wan),
//              also a plain network card without a switch behind it
//   swconfig   older switch drivers: the ports are only known to "swconfig",
//              and what can be set depends on the driver
//
// A port belongs to one network (its "job"): the home network, guests,
// cameras… On dsa that is the bridge, or the bridge VLAN, it is in.
//
// Changes that can cut the app off go through core.apply() (undone after 90 s
// unless the app confirms). The port to the internet or to the main router
// can't be turned off at all.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const NET = '/sys/class/net/';
const STATE = core.RUN + '/jacks.json';      // what the watcher counted
const OFF = core.RUN + '/jacks_off.json';    // ports Doorman turned off, to turn on again
const UPLINK = core.RUN + '/uplink.json';
const EVERY = 55;                            // seconds between two looks
const HOUR = 3600, AGAIN = 86400;            // the same trouble is told once a day
const MANY_DROPS = 5, MANY_ERRORS = 100;
const SLOW_BYTES = 20000000;                 // a sleeping device links slowly too, but moves no data

function num(path) { return +(trim(fs.readfile(path) ?? '') || 0); }
function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : filter(split('' + v, /[ ,]+/), (x) => length(x)); }
function is_id(x) { return !!match('' + (x ?? ''), /^[a-z][a-z0-9_-]{0,14}$/s); }
function sec(id) { return 'jack_' + replace(id, /-/g, '_'); }

// --- Old switches (swconfig) ---

function sw(args) { return core.sh('swconfig dev ' + args); }

// "swconfig dev X help": the ports and what can be set.
function parse_help(txt) {
	let m = match(txt ?? '', /ports: ([0-9]+) \(cpu @ ([0-9]+)\)/);
	if (!m) return null;
	let r = { count: +m[1], cpu: +m[2], global: {}, port: {} }, at = null;
	for (let line in split(txt, '\n')) {
		let h = match(line, /^\s*--(switch|vlan|port)/);
		if (h) { at = h[1]; continue; }
		let a = match(line, /^\s*Attribute [0-9]+ \([a-z]+\): (\S+)/);
		if (a && at == 'switch') r.global[a[1]] = true;
		if (a && at == 'port') r.port[a[1]] = true;
	}
	return r;
}

// "swconfig dev X port N show"
function parse_port(txt) {
	let r = { up: false, speed: null, full: true, rx: 0, tx: 0, errors: 0, set: {} };
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^\s*link: .*link:(up|down)(.*)$/s);
		if (m) {
			r.up = m[1] == 'up';
			let s = match(m[2], /speed:([0-9]+)/);
			r.speed = r.up && s ? +s[1] : null;
			r.full = !match(m[2], /half-duplex/);
			continue;
		}
		if ((m = match(line, /^\t([a-z_]+): ([0-9]+)$/s))) { r.set[m[1]] = +m[2]; continue; }
		// Every driver has its own names for the counters.
		if (!(m = match(line, /^\s*([A-Za-z0-9_]+)\s*:\s*([0-9]+)/))) continue;
		let k = lc(m[1]), v = +m[2];
		if (k in ['ifinoctets', 'rxgoodbyte', 'rxbytes']) r.rx = v;
		else if (k in ['ifoutoctets', 'txbyte', 'txbytes']) r.tx = v;
		else if (k in ['dot3statsfcserrors', 'dot3statssymbolerrors', 'rxfcserr', 'rxalignerr', 'rxcrcerr']) r.errors += v;
	}
	return r;
}

// "arl_table", where a driver has it: port number -> devices.
function parse_arl(txt) {
	let r = {};
	for (let line in split(txt ?? '', '\n')) {
		let m = match(lc(line), /^port ([0-9]+): mac ([0-9a-f:]{17})/);
		if (m) push(r[m[1]] ??= [], m[2]);
	}
	return r;
}

let found = null, searched = false;
function old_switch() {
	if (searched) return found;
	searched = true;
	if (!fs.stat('/sbin/swconfig')) return null;
	let m = match(core.sh('swconfig list'), /Found: (\S+) - (\S+)/);
	let help = m ? parse_help(sw(core.shq(m[1]) + ' help')) : null;
	if (!help) return null;
	// Names from the board description; without it, every port but the CPU's.
	let ports = [], board = core.read_json('/etc/board.json', {}).switch?.[m[1]]?.ports ?? [];
	for (let p in board) {
		if (p.device != null) continue;
		push(ports, { n: p.num, id: (p.role ?? 'port') + (p.index ?? (p.role == 'wan' ? '' : p.num)), wan: p.role == 'wan' });
	}
	if (!length(ports)) for (let i = 0; i < help.count; i++) if (i != help.cpu) push(ports, { n: i, id: 'port' + i, wan: false });
	return found = { ...help, name: m[1], chip: m[2], ports };
}

// --- Ports that are network devices ---

function members(c) {
	let r = {};
	c.foreach('network', 'device', (s) => { if (s.type == 'bridge' && s.name) for (let p in as_list(s.ports)) r[p] = s.name; });
	return r;
}

function base_device(dev) { return replace(dev ?? '', /[.@].*$/, ''); }

function card_ports(c) {
	let out = [], used = members(c), wan = base_device(c.get('network', 'wan', 'device'));
	for (let n in sort(fs.lsdir(NET) ?? [])) {
		let type_ = match(fs.readfile(NET + n + '/uevent') ?? '', /DEVTYPE=(\S+)/)?.[1];
		if (type_ != 'dsa' && (type_ || !fs.stat(NET + n + '/device'))) continue;
		if (fs.stat(NET + n + '/dsa')) continue;                 // the switch's own link to the CPU
		if (!is_id(n) || match(n, /^(usb|wwan|wlan|phy)/)) continue;
		if (type_ != 'dsa' && !used[n] && n != wan) continue;      // a card nothing uses
		push(out, { id: n, wan: n == wan || (!length(wan) && n == 'wan') });
	}
	return out;
}

// "1000baseT-F" -> 1000: the fastest in a list.
function fastest(list) {
	let r = 0;
	for (let x in list ?? []) { let m = match(x, /^([0-9]+)base/); if (m && +m[1] > r) r = +m[1]; }
	return r || null;
}

function read_card(id, dev) {
	let d = NET + id + '/', st = d + 'statistics/', up = num(d + 'carrier') == 1, speed = num(d + 'speed');
	return {
		up, speed: up && speed > 0 ? speed : null, full: trim(fs.readfile(d + 'duplex') ?? '') != 'half',
		on: (hex(trim(fs.readfile(d + 'flags') ?? '0')) & 1) == 1,
		max: fastest(dev?.['link-supported']), partner: up ? fastest(dev?.['link-partner-advertising']) : null,
		rx: num(st + 'rx_bytes'), tx: num(st + 'tx_bytes'), changes: num(d + 'carrier_changes'),
		errors: num(st + 'rx_crc_errors') + num(st + 'rx_frame_errors') + num(st + 'rx_length_errors'),
	};
}

// --- Both ---

// Every port with its live state. quick: only what the watcher needs.
function read(c, quick) {
	let s = old_switch(), out = [];
	if (s) {
		let cmd = join('; ', map(s.ports, (p) => sprintf('echo "=%d"; swconfig dev %s port %d show', p.n, core.shq(s.name), p.n)));
		let by = {};
		for (let part in split('\n' + core.sh(cmd), '\n=')) { let m = match(part, /^([0-9]+)\n/); if (m) by[m[1]] = part; }
		for (let p in s.ports) {
			let r = parse_port(by['' + p.n]);
			push(out, { ...p, ...r, on: !r.set.disable, max: null, partner: null, changes: null, loop: r.set.loop == 1 });
		}
		return out;
	}
	let all = core.parse_json(core.sh('ubus call network.device status'), {});
	return map(card_ports(c), (p) => ({ ...p, ...read_card(p.id, all[p.id]), loop: false }));
}

function title(p, name) {
	if (length(name ?? '')) return name;
	if (p.wan) return 'Internet';
	let m = match(p.id, /^(lan|port|eth|sfp)-?([0-9]*)$/s);
	return !m ? p.id : m[1] == 'sfp' ? trim('SFP ' + m[2]) : length(m[2]) ? 'Port ' + (m[1] == 'eth' ? +m[2] + 1 : m[2]) : 'Port';
}

// The devices behind every port, from the address tables.
function devices(ports) {
	let s = old_switch(), out = {};
	if (s) {
		if (!s.global.arl_table) return null;
		let t = parse_arl(sw(core.shq(s.name) + ' get arl_table'));
		for (let p in s.ports) out[p.id] = t['' + p.n] ?? [];
		return out;
	}
	let map_ = require('doorman.netmap');
	for (let e in map_.fdb_entries()) {
		let p = map_.port_name(e.dev);
		if (p) push(out[p] ??= [], e.mac);
	}
	return out;
}

// On an old switch nothing says which port leads to the main router. So ask it
// for answers of a rare size, and see where they come in.
function ping_uplink(s, gateway) {
	if (!match(gateway ?? '', /^[0-9.]+$/s)) return null;
	const N = 60;
	let count = () => {
		let r = {};
		for (let p in s.ports) {
			let t = sw(sprintf('%s port %d get mib', core.shq(s.name), p.n)), m = match(t, /ifInUcastPkts\s*:\s*([0-9]+)/), o = match(t, /ifOutUcastPkts\s*:\s*([0-9]+)/);
			if (m && o) r[p.id] = [+m[1], +o[1]];
		}
		return r;
	};
	let a = count();
	if (!length(a)) return null;
	system(sprintf('i=0; while [ $i -lt %d ]; do ping -c 1 -W 1 %s & i=$((i+1)); [ $((i %% 10)) = 0 ] && wait; done >/dev/null 2>&1; wait', N, gateway));
	let b = count(), hit = filter(keys(a), (id) => b[id][0] - a[id][0] >= N * 0.8 && b[id][1] - a[id][1] >= N * 0.8);
	return length(hit) == 1 ? hit[0] : null;
}

// The port that leads to the internet (or to the main router). look: may take
// a few seconds to find out.
function uplink(c, ports, look) {
	let own = c.get('doorman', 'main', 'uplink_port');
	if (own && length(filter(ports, (p) => p.id == own))) return own;
	let wan = require('doorman.system').wan_status(), s = old_switch();
	let w = filter(ports, (p) => p.wan)[0]?.id;
	if (s) {
		if (w) return w;
		let up = join(' ', map(filter(ports, (p) => p.up), (p) => p.id)), last = core.read_json(UPLINK, {});
		if (last.up == up && last.id) return last.id;
		if (!look || !wan.up) return null;
		let id = ping_uplink(s, wan.gateway);
		core.ensure_dir(core.RUN);
		core.write_json(UPLINK, { up, id });
		return id;
	}
	let dev = base_device(c.get('network', wan.interface ?? '', 'device') ?? wan.device);
	if (length(filter(ports, (p) => p.id == dev))) return dev;
	// Through a bridge (an access point): the port the gateway answers on.
	let map_ = require('doorman.netmap'), mac = map_.parse_arp(fs.readfile('/proc/net/arp'))[wan.gateway ?? ''];
	for (let e in (mac ? map_.fdb_entries() : [])) if (e.mac == mac) return map_.port_name(e.dev);
	return w ?? null;
}

// --- Which network a port is in ---

function vlan_port(x) { let m = match(x, /^([^:*]+)(:t)?/); return { port: m?.[1], tagged: !!m?.[2] }; }

// Port -> the interface it feeds; '' when it carries several VLANs.
function networks_of(c) {
	let dev = {}, out = {}, tagged = {}, filtering = {};
	c.foreach('network', 'interface', (s) => { if (s.device) dev[s.device] ??= s['.name']; });
	c.foreach('network', 'bridge-vlan', (s) => {
		filtering[s.device] = true;
		for (let x in as_list(s.ports)) {
			let p = vlan_port(x);
			if (p.tagged) tagged[p.port] = true;
			else out[p.port] = dev[s.device + '.' + s.vlan] ?? null;
		}
	});
	for (let p in keys(tagged)) out[p] = '';
	for (let p, br in members(c)) if (!filtering[br]) out[p] = dev[br] ?? null;
	return out;
}

// What a port can be used for. Only where Doorman runs the networks.
function jobs(c) {
	let list = [{ id: 'lan', title: 'Home', text: 'Like every other device at home' }];
	let nets = require('doorman.networks').list().networks, has = {};
	for (let n in nets) {
		if (n.name == 'lan') continue;
		has[n.name] = true;
		let text = n.access.internet ? 'Internet only, can\'t see your home network' : 'No internet';
		if (length(n.access.reach)) text = 'Internet and your home network';
		push(list, { id: n.name, title: n.name == 'guest' ? 'Guest' : n.name == 'cameras' ? 'Cameras, no internet' : n.name, text });
	}
	if (!has.guest) push(list, { id: 'guest', title: 'Guest', text: 'Set up guest WiFi first', missing: true });
	if (!has.cameras) push(list, { id: 'cameras', title: 'Cameras, no internet', text: 'You can watch them at home, but they reach nothing outside' });
	return list;
}

function take_out(c, port) {
	// An empty list can't be saved: the option goes then.
	let put = (id, list) => { if (length(list)) c.set('network', id, 'ports', list); else c.delete('network', id, 'ports'); };
	c.foreach('network', 'device', (s) => {
		if (s.type == 'bridge' && port in as_list(s.ports)) put(s['.name'], filter(as_list(s.ports), (x) => x != port));
	});
	c.foreach('network', 'bridge-vlan', (s) => {
		let keep = filter(as_list(s.ports), (x) => vlan_port(x).port != port);
		if (length(keep) != length(as_list(s.ports))) put(s['.name'], keep);
	});
}

function join_network(c, port, net) {
	let dev = c.get('network', net, 'device') ?? '', m = match(dev, /^(.+)\.([0-9]+)$/s);
	let bridge = m ? m[1] : dev, section = null, vlan = null;
	c.foreach('network', 'device', (s) => { if (s.type == 'bridge' && s.name == bridge) section = s['.name']; });
	if (!section) return { error: 'this network has no ports of its own' };
	if (m) {
		c.foreach('network', 'bridge-vlan', (s) => { if (s.device == bridge && +s.vlan == +m[2]) vlan = s['.name']; });
		if (!vlan) return { error: 'this network has no ports of its own' };
	}
	take_out(c, port);
	c.set('network', section, 'ports', sort([...as_list(c.get('network', section, 'ports')), port]));
	if (vlan) c.set('network', vlan, 'ports', [...as_list(c.get('network', vlan, 'ports')), port + ':u*']);
	return null;
}

// --- Trouble ---

// What is wrong with a port, in words, or null. h: what the watcher counted.
function trouble(p, h) {
	if (p.loop) return { level: 'bad', title: 'Loop', text: 'A cable from this port leads back to the switch. Unplug it, or the whole network gets slow.' };
	if (!p.on || !p.up) return null;
	if (h?.drops >= MANY_DROPS) return { level: 'warn', title: 'Link keeps dropping', text: sprintf('%d times in the last hour. Often a loose plug or a bad cable.', h.drops) };
	if (h?.errors >= MANY_ERRORS) return { level: 'warn', title: 'Cable errors', text: sprintf('%d damaged packets in the last hour. Try another cable.', h.errors) };
	if (!p.full) return { level: 'warn', title: 'Half duplex', text: 'It can\'t send and receive at the same time. Try another cable, or restart the link.' };
	if (p.max >= 1000 && p.partner >= 1000 && p.speed && p.speed < 1000)
		return { level: 'warn', title: sprintf('Only %d Mbps', p.speed), text: 'Both ends can do 1 Gbps. Usually one of the wires in the cable or plug is broken: try another cable.' };
	if (h?.slow) return { level: 'warn', title: sprintf('Only %d Mbps', p.speed ?? 0), text: sprintf('It was %d Mbps before. Often a bad cable or a loose plug.', h.best ?? 1000) };
	if (p.max >= 1000 && p.partner && p.partner < 1000)
		return { level: 'info', title: null, text: sprintf('The device on the other end can\'t do more than %d Mbps.', p.partner) };
	return null;
}

// One look at one port. h: what is remembered of it (changed here). Returns
// the events to raise.
function look(h, p, now) {
	let out = [], tell = (kind, data) => {
		h.told ??= {};
		if (now - (h.told[kind] ?? 0) < AGAIN && now >= (h.told[kind] ?? 0)) return;
		h.told[kind] = now;
		push(out, [kind, data]);
	};
	// How often the link changed: the kernel counts, or else what is seen here.
	h.seen ??= 0;
	if (h.up != null && h.up != p.up) h.seen++;
	h.up = p.up;
	let changes = p.changes ?? h.seen;
	let w = h.from;
	if (!w || now < w.t || changes < w.c || p.errors < w.e) w = h.from = { t: now, c: changes, e: p.errors };
	h.drops = int((changes - w.c) / 2);
	h.errors = p.errors - w.e;
	if (p.on && h.drops >= MANY_DROPS) tell('port_drops', { times: h.drops, minutes: max(1, int((now - w.t) / 60)) });
	if (p.on && h.errors >= MANY_ERRORS) tell('port_errors', { errors: h.errors });
	if (now - w.t >= HOUR) h.from = { t: now, c: changes, e: p.errors };
	if (p.loop) tell('port_loop', {});

	if (p.up && p.speed > (h.best ?? 0)) h.best = p.speed;
	// Slower than both ends can, or than it was. Many devices link slowly
	// while they sleep, so it counts only once data was moved.
	let could = p.partner ? min(p.partner, p.max ?? p.partner) : h.best;
	if (p.up && p.speed && p.speed < 1000 && could >= 1000) {
		h.slow_from ??= { t: now, b: p.rx + p.tx };
		if (p.rx + p.tx < h.slow_from.b) h.slow_from = { t: now, b: p.rx + p.tx };
		h.slow = now - h.slow_from.t >= 600 && p.rx + p.tx - h.slow_from.b >= SLOW_BYTES;
		if (h.slow) tell('port_slow', { speed: p.speed, could });
	} else { delete h.slow_from; h.slow = false; }
	return out;
}

// Ports turned off stay off, also after a restart or when something else
// brought them back. Old switches keep it in their own settings.
function apply_state() {
	if (old_switch()) return;
	let c = core.cursor(), was = core.read_json(OFF, []), now = [];
	c.foreach('doorman', 'jack', (s) => {
		if (s.off != '1' || !is_id(s.port) || !fs.stat(NET + s.port)) return;
		push(now, s.port);
		if (hex(trim(fs.readfile(NET + s.port + '/flags') ?? '0')) & 1) system('ip link set ' + core.shq(s.port) + ' down');
	});
	for (let p in was) if (!(p in now) && is_id(p)) system('ip link set ' + core.shq(p) + ' up');
	if (sprintf('%J', was) != sprintf('%J', now)) { core.ensure_dir(core.RUN); core.write_json(OFF, now); }
}

let last_look = 0;
function tick() {
	apply_state();
	let now = core.now();
	if (now - last_look < EVERY && now >= last_look) return;
	last_look = now;
	let c = core.cursor(), st = core.read_json(STATE, {});
	for (let p in read(c)) {
		let h = st[p.id] ??= {};
		for (let e in look(h, p, now)) core.event(e[0], { port: p.id, name: title(p, c.get('doorman', sec(p.id), 'name')), ...e[1] });
	}
	core.ensure_dir(core.RUN);
	core.write_json(STATE, st);
}

// --- For the app ---

function mirror_of(c, s, by) {
	let id = null;
	c.foreach('network', 'switch', (x) => { if (x.name == s.name) id = x['.name']; });
	let g = (o) => id ? c.get('network', id, o) : null;
	let mirror = g('enable_mirror_rx') == '1' || g('enable_mirror_tx') == '1'
		? { from: by[g('mirror_source_port') ?? ''] ?? null, to: by[g('mirror_monitor_port') ?? ''] ?? null } : null;
	return { id, loop: g('enable_loop_detect') == '1', igmp: g('enable_igmp_snooping') == '1', mirror,
		trunks: map(filter(['trunk0', 'trunk1'], (t) => s.global[t]), (t, i) => ({ id: t,
			ports: map(filter(s.ports, (p) => (p.n < 4) == (t == 'trunk0') && p.n < 8), (p) => p.id),
			members: filter(map(as_list(g(t)), (n) => by[n]), (x) => x) })) };
}

function vlans_of(c, s) {
	let r = {};
	c.foreach('network', 'switch_vlan', (v) => {
		if (v.device != s.name) return;
		for (let x in as_list(v.ports)) { let m = match(x, /^([0-9]+)(t?)$/s); if (m && !length(m[2])) r[m[1]] = +(v.vid ?? v.vlan); }
	});
	return r;
}

function status(fast) {
	let c = core.cursor(), s = old_switch(), mode = require('doorman.mode').status().mode;
	let ports = read(c), up = uplink(c, ports, !fast), st = core.read_json(STATE, {});
	let by = {}, nets = {}, vl = {}, dev = devices(ports);
	if (s) { for (let p in s.ports) by['' + p.n] = p.id; vl = vlans_of(c, s); }
	else nets = networks_of(c);
	let can = {
		off: s ? !!s.port.disable : true, restart: s ? !!s.port.disable : true, blink: !!s?.port?.led,
		limits: !!s?.port?.igr_rate && !!s?.port?.egr_rate, jobs: !s && mode == 'router', vlan: !!s && mode == 'switch',
		loop: !!s?.global?.enable_loop_detect, igmp: !!s?.global?.enable_igmp_snooping, mirror: !!s?.global?.mirror_source_port, trunk: !!s?.global?.trunk0,
	};
	return {
		kind: s ? 'swconfig' : 'dsa', mode, chip: s?.chip ?? null, can, uplink: up, uplink_set: !!c.get('doorman', 'main', 'uplink_port'),
		time: core.mono(), jobs: can.jobs ? jobs(c) : [],
		switch: s ? mirror_of(c, s, by) : null,
		ports: map(ports, (p) => {
			let name = c.get('doorman', sec(p.id), 'name') ?? '', off = c.get('doorman', sec(p.id), 'off') == '1';
			return {
				id: p.id, name, title: title(p, name), wan: p.wan, uplink: p.id == up, on: s ? p.on : p.on && !off, up: p.up,
				speed: p.speed, full: p.full, max: p.max, partner: p.partner, rx: p.rx, tx: p.tx, errors: p.errors, drops: st[p.id]?.drops ?? 0,
				loop: p.loop, trouble: trouble({ ...p, on: p.on && !off }, st[p.id]), devices: dev ? (dev[p.id] ?? []) : null,
				job: can.jobs && !p.wan ? (nets[p.id] ?? null) : null, vlan: s ? (vl['' + p.n] ?? null) : null,
				limit: s && can.limits ? { down: p.set.egr_rate ?? 0, up: p.set.igr_rate ?? 0 } : null, blink: s ? p.set.led == 1 : false,
				// The JRDU4311's eighth light shares its pin with the link to the CPU.
				can_blink: can.blink && !(s.chip == 'rtl8370b' && p.n == 7),
			};
		}),
	};
}

function find(id) {
	let c = core.cursor(), ports = read(c), p = filter(ports, (x) => x.id == id)[0];
	return p ? { c, ports, p } : { error: 'no such port' };
}

function port_section(c, s, p) {
	let id = null;
	c.foreach('network', 'switch_port', (x) => { if (x.device == s.name && +x.port == p.n) id = x['.name']; });
	if (!id) {
		id = 'port_' + p.id;
		c.set('network', id, 'switch_port');
		c.set('network', id, 'device', s.name);
		c.set('network', id, 'port', '' + p.n);
	}
	return id;
}

// A port in a VLAN: devices on it are untagged, and the port to the main
// router carries that VLAN's number.
function set_vlan(c, s, p, vid, up) {
	if (vid < 1 || vid > 4094) return { error: 'the VLAN number must be 1-4094' };
	let target = null, home = null;
	c.foreach('network', 'switch_vlan', (v) => {
		if (v.device != s.name) return;
		if (+(v.vid ?? v.vlan) == vid) target = v['.name'];
		if (('' + s.cpu) in as_list(v.ports)) home = v['.name'];
	});
	for (let v in [target, home]) if (v && ((p.n + 't') in as_list(c.get('network', v, 'ports')))) return { error: 'this port carries several VLANs; change it in LuCI' };
	if (!target) {
		if (vid > (s.vlans ?? 4094)) return { error: 'this switch can\'t do that VLAN number' };
		target = c.add('network', 'switch_vlan');
		c.set('network', target, 'device', s.name);
		c.set('network', target, 'vlan', '' + vid);
	}
	let empty = [];
	c.foreach('network', 'switch_vlan', (v) => {
		if (v.device != s.name || v['.name'] == target) return;
		let keep = filter(as_list(v.ports), (x) => x != '' + p.n);
		if (length(keep) == length(as_list(v.ports))) return;
		// Only the way to the main router left: nobody uses this VLAN any more.
		if (v['.name'] != home && !length(filter(keep, (x) => x != up.n + 't'))) push(empty, v['.name']);
		else c.set('network', v['.name'], 'ports', join(' ', keep));
	});
	for (let v in empty) c.delete('network', v);
	let list = filter(as_list(c.get('network', target, 'ports')), (x) => x != '' + p.n);
	push(list, '' + p.n);
	if (target != home && !((up.n + 't') in list)) push(list, up.n + 't');
	c.set('network', target, 'ports', join(' ', list));
	return null;
}

// f: { name, on, job, vlan, limit: { down, up } } (kbit/s); one or more.
function set(id, f) {
	f ??= {};
	let x = find(id);
	if (x.error) return x;
	let s = old_switch(), p = x.p;
	if ('name' in f) {
		let name = trim('' + (f.name ?? ''));
		if (length(name) > 30 || match(name, /[[:cntrl:]]/)) return { error: 'the name can have up to 30 characters' };
		x.c.set('doorman', sec(id), 'jack');
		x.c.set('doorman', sec(id), 'port', id);
		if (length(name)) x.c.set('doorman', sec(id), 'name', name); else x.c.delete('doorman', sec(id), 'name');
		x.c.commit('doorman');
		if (length(keys(f)) == 1) return { ok: true };
	}
	let up = uplink(x.c, x.ports, true);
	if ('on' in f && !f.on) {
		if (id == up) return { error: 'this port leads to the internet, so it can\'t be turned off here' };
		// Without knowing which one it is, a wrong guess cuts everything off.
		if (!up) return { error: 'first pick the port that leads to the main router' };
	}
	if (s) {
		let l = f.limit;
		if ('on' in f && !s.port.disable) return { error: 'this switch can\'t turn ports off' };
		if (l && (!s.port.igr_rate || !s.port.egr_rate)) return { error: 'this switch can\'t limit ports' };
		if (l) for (let k in ['down', 'up']) if (type(l[k] ?? 0) != 'int' || (l[k] ?? 0) < 0 || (l[k] ?? 0) > 1000000 || (l[k] > 0 && l[k] < 64)) return { error: 'the limit must be 64 kbit/s to 1 Gbit/s' };
		if ('job' in f) return { error: 'this router\'s ports can\'t be split into networks here' };
		if ('vlan' in f) {
			if (require('doorman.mode').status().mode != 'switch') return { error: 'change this router\'s VLANs in LuCI' };
			if (!up) return { error: 'first pick the port that leads to the main router' };
			if (id == up) return { error: 'this port leads to the main router and carries every VLAN' };
		}
		return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
			let q = port_section(c, s, p);
			let put = (o, v) => { if (v) c.set('network', q, o, '' + v); else c.delete('network', q, o); };
			if ('on' in f) put('disable', f.on ? 0 : 1);
			if (l) { put('igr_rate', int((l.up ?? 0) / 8) * 8); put('egr_rate', int((l.down ?? 0) / 8) * 8); }
			if ('vlan' in f) return set_vlan(c, s, p, int(f.vlan) || 0, filter(x.ports, (y) => y.id == up)[0]);
		});
	}
	if (f.limit || 'vlan' in f) return { error: 'this router can\'t do that per port' };
	if ('job' in f) {
		if (require('doorman.mode').status().mode != 'router') return { error: 'the main router decides which network this is' };
		if (p.wan || id == up) return { error: 'this port leads to the internet' };
		if (networks_of(x.c)[id] === '') return { error: 'this port carries several VLANs; change it under VLANs' };
		let j = filter(jobs(x.c), (y) => y.id == f.job)[0];
		if (!j) return { error: 'no such network' };
		if (j.missing) return { error: 'set up guest WiFi first' };
		let r = core.apply(['network', 'dhcp', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload'], (c) => {
			if (f.job == 'cameras' && c.get('network', 'cameras') != 'interface') {
				let e = require('doorman.networks').create(c, { name: 'cameras', preset: 'isolated', watch: true });
				if (e) return e;
			}
			return join_network(c, id, f.job);
		});
		// The device keeps its old address until its link drops: do that once.
		if (!r.error) system(sprintf('(sleep 4; ip link set %s down; sleep 2; ip link set %s up) >/dev/null 2>&1 </dev/null &', id, id));
		return r;
	}
	if ('on' in f) return core.apply(['doorman'], ['/usr/bin/doorman ports-apply'], (c) => {
		c.set('doorman', sec(id), 'jack');
		c.set('doorman', sec(id), 'port', id);
		if (f.on) c.delete('doorman', sec(id), 'off'); else c.set('doorman', sec(id), 'off', '1');
	});
	return { ok: true };
}

// Unplug and plug in again, without the walk. In the background: it may be the
// very port the app comes through.
function restart(id) {
	let x = find(id), s = old_switch();
	if (x.error) return x;
	if (!x.p.on) return { error: 'this port is turned off' };
	if (s && !s.port.disable) return { error: 'this switch can\'t restart a single port' };
	if (id == uplink(x.c, x.ports)) require('doorman.outages').planned();
	let dev = s ? 'swconfig dev ' + core.shq(s.name) : null;
	let cmd = s ? sprintf('%s port %d set disable 1; %s set apply; sleep 3; %s port %d set disable 0; %s set apply', dev, x.p.n, dev, dev, x.p.n, dev)
		: sprintf('ip link set %s down; sleep 3; ip link set %s up', id, id);
	system(sprintf('(sleep 1; %s) >/dev/null 2>&1 </dev/null &', cmd));
	return { ok: true };
}

// The port's light blinks for half a minute, to find it on the switch.
function blink(id, on) {
	let x = find(id), s = old_switch();
	if (x.error) return x;
	if (!s?.port?.led) return { error: 'the lights of this router can\'t be set per port' };
	let usual = 0;
	x.c.foreach('network', 'switch_port', (y) => { if (y.device == s.name && +y.port == x.p.n) usual = int(y.led ?? 0) || 0; });
	if (usual == 1) usual = 0;
	let led = (v) => sprintf('swconfig dev %s port %d set led %d', core.shq(s.name), x.p.n, v);
	let mark = core.RUN + '/blink_' + x.p.n;
	core.ensure_dir(core.RUN);
	fs.writefile(mark, '' + core.mono());
	if (!on) { fs.unlink(mark); return system(led(usual)) == 0 ? { ok: true } : { error: 'this port\'s light can\'t be set' }; }
	if (system(led(1) + ' 2>/dev/null') != 0) return { error: 'this port\'s light can\'t be set' };
	let me = trim(fs.readfile(mark));
	system(sprintf('(sleep 30; [ "$(cat %s 2>/dev/null)" = %s ] && %s; true) >/dev/null 2>&1 </dev/null &', mark, me, led(usual)));
	return { ok: true, seconds: 30 };
}

// The whole switch. f: { loop, igmp, mirror: { from, to } | null, trunks: { trunk0: [ids] }, uplink }
function set_switch(f) {
	f ??= {};
	let c0 = core.cursor(), ports = read(c0), s = old_switch(), by = {};
	for (let p in ports) by[p.id] = p;
	if ('uplink' in f) {
		if (f.uplink && !by[f.uplink]) return { error: 'no such port' };
		if (f.uplink) c0.set('doorman', 'main', 'uplink_port', f.uplink); else c0.delete('doorman', 'main', 'uplink_port');
		c0.commit('doorman');
		fs.unlink(UPLINK);
		return { ok: true };
	}
	if (!s) return { error: 'this router has no switch settings' };
	let up = uplink(c0, ports, true), vl = vlans_of(c0, s);
	if (f.mirror) {
		let a = by[f.mirror.from], b = by[f.mirror.to];
		if (!s.global.mirror_source_port) return { error: 'this switch can\'t copy a port' };
		if (!a || !b || a.id == b.id) return { error: 'pick two different ports' };
		if (b.id == up) return { error: 'the copy can\'t go to the port that leads to the main router' };
	}
	for (let t, ids in f.trunks ?? {}) {
		if (!match(t, /^trunk[01]$/s) || !s.global[t]) return { error: 'this switch can\'t join ports' };
		if (type(ids) != 'array' || length(ids) == 1) return { error: 'joining needs at least two ports' };
		for (let id in ids) {
			let p = by[id];
			if (!p || p.n > 7 || (p.n < 4) != (t == 'trunk0')) return { error: 'only ports 1-4, or 5-8, can be joined' };
			if (id == up) return { error: 'the port that leads to the main router can\'t be joined here' };
			if (vl['' + p.n] != vl['' + by[ids[0]].n]) return { error: 'joined ports must be in the same VLAN' };
		}
	}
	return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
		let id = mirror_of(c, s, {}).id;
		if (!id) return { error: 'no settings for this switch found' };
		let put = (o, v) => { if (v != null && v !== false && v !== '') c.set('network', id, o, '' + (v === true ? 1 : v)); else c.delete('network', id, o); };
		if ('loop' in f) put('enable_loop_detect', !!f.loop);
		if ('igmp' in f) put('enable_igmp_snooping', !!f.igmp);
		if ('mirror' in f) {
			put('enable_mirror_rx', !!f.mirror); put('enable_mirror_tx', !!f.mirror);
			put('mirror_source_port', f.mirror ? by[f.mirror.from].n : null); put('mirror_monitor_port', f.mirror ? by[f.mirror.to].n : null);
		}
		for (let t, ids in f.trunks ?? {}) put(t, join(' ', map(ids, (i) => by[i].n)));
	});
}

return { status, set, restart, blink, set_switch, tick, apply_state, read, look, trouble, title, networks_of, old_switch, parse_help, parse_port, parse_arl };
