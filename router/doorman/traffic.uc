// What the network is doing right now: live connections (from conntrack),
// apps in use (nlbwmon's protocol counts) and what the router's own
// processes use (CPU and memory). Read-only; for the web app's Traffic page
// and the Router page.

'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PROTO = { '1': 'ICMP', '6': 'TCP', '17': 'UDP', '58': 'ICMPv6' };
const MAX_CONNS = 400;

// Port names from nlbwmon's table ("6 443 HTTPS"), plus a few it doesn't know.
let port_names = null;
function service(proto, port) {
	if (!port_names) {
		port_names = {
			'17:443': 'QUIC', '17:3478': 'Calls (STUN)', '17:3479': 'Calls (STUN)', '17:19302': 'Google Meet',
			'17:51820': 'WireGuard', '17:41641': 'Tailscale', '6:853': 'DNS over TLS', '17:853': 'DNS over QUIC',
			'6:5222': 'Chat (XMPP)', '6:5228': 'Google Play', '6:8883': 'Smart home (MQTT)', '6:1883': 'Smart home (MQTT)',
			'17:3074': 'Xbox Live', '17:3659': 'EA games', '17:9308': 'PlayStation', '6:3478': 'Calls (STUN)',
		};
		for (let line in split(fs.readfile('/usr/share/nlbwmon/protocols') ?? '', '\n')) {
			let f = split(trim(line), /\s+/);
			if (length(f) >= 3 && f[1] != '0') port_names[f[0] + ':' + f[1]] ??= join(' ', slice(f, 2));
		}
	}
	let num = { TCP: '6', UDP: '17' }[proto];
	if (!num || !port) return proto;
	return port_names[num + ':' + port] ?? (port >= 27000 && port <= 27100 ? 'Steam' : sprintf('%s %d', proto, port));
}

function private_ip(ip) {
	return !!match(ip, /^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|127\.|169\.254\.|fe80:|fd|fc|::1$)/);
}

// LAN devices by IP: name from Doorman's list, else the DHCP lease name.
function names_by_ip() {
	let out = {};
	for (let line in split(fs.readfile('/tmp/dhcp.leases') ?? '', '\n')) {
		let f = split(line, ' ');
		if (length(f) >= 4) out[f[2]] = { mac: lc(f[1]), name: f[3] != '*' ? f[3] : '' };
	}
	for (let line in split(core.sh('ip neigh show 2>/dev/null'), '\n')) {
		let m = match(line, /^(\S+) dev \S+ lladdr ([0-9a-f:]{17})/);
		if (m && !out[m[1]]) out[m[1]] = { mac: m[2], name: '' };
	}
	let c = core.cursor();
	c.foreach('doorman', 'device', (s) => {
		let mac = lc(s.mac ?? '');
		if (!s.name) return;
		for (let ip, d in out) if (d.mac == mac) d.name = s.name;
	});
	return out;
}

// Connections from devices on the network to the internet, biggest first.
// Each conntrack line has the original direction (device -> internet) and
// the reply direction; their byte counts are upload and download.
function conns() {
	let raw = fs.readfile('/proc/net/nf_conntrack');
	if (raw == null) return { available: false };
	let lan = core.cursor().get('network', 'lan', 'ipaddr');
	let router = split((type(lan) == 'array' ? lan[0] : lan) ?? '', '/')[0];
	let who = names_by_ip();
	let out = [], total = 0;
	for (let line in split(raw, '\n')) {
		if (!length(line)) continue;
		total++;
		let src = match(line, /src=(\S+)/), dst = match(line, /dst=(\S+)/);
		if (!src || !dst) continue;
		let from = src[1], to = dst[1];
		if (from == router || !private_ip(from) || private_ip(to)) continue;
		let f = split(line, /\s+/);
		let proto = PROTO[f[3]] ?? f[2];
		let dport = match(line, /dport=(\d+)/);
		let bytes = [];
		for (let m in match(line, /bytes=(\d+)/g)) push(bytes, +m[1]);
		let state = match(line, /\b(ESTABLISHED|SYN_SENT|SYN_RECV|TIME_WAIT|CLOSE_WAIT|FIN_WAIT|CLOSE|LAST_ACK)\b/);
		let d = who[from];
		push(out, {
			ip: from, mac: d?.mac ?? null, device: d?.name || null,
			proto, to, port: dport ? +dport[1] : null, service: service(proto, dport ? +dport[1] : 0),
			up: bytes[0] ?? 0, down: bytes[1] ?? 0, state: state ? lc(state[1]) : null,
			ttl: +f[4] || null,
		});
	}
	sort(out, (a, b) => (b.down + b.up) - (a.down + a.up));
	let max = +trim(fs.readfile('/proc/sys/net/netfilter/nf_conntrack_max') ?? '0');
	return { available: true, total, max, shown: min(length(out), MAX_CONNS), internet: length(out), connections: slice(out, 0, MAX_CONNS) };
}

// Apps in use since nlbwmon's period began, by protocol name; with a mac,
// only that device's.
function apps(mac) {
	if (!fs.stat('/usr/sbin/nlbw')) return { available: false, small: core.small() };
	let j = core.parse_json(core.sh('nlbw -c json -g mac,layer7'), {});
	let cols = j.columns ?? [];
	let at = (n) => index(cols, n);
	let im = at('mac'), il = at('layer7'), ir = at('rx_bytes'), it = at('tx_bytes'), ic = at('conns');
	let by = {};
	mac = mac ? lc(mac) : null;
	let moved = require('doorman.devices').moved();
	for (let row in j.data ?? []) {
		let m = lc(row[im] ?? '');
		m = moved[m] ?? m;
		if (mac && m != mac) continue;
		let name = row[il] || 'Other';
		let a = by[name] ??= { name, down: 0, up: 0, conns: 0, devices: {} };
		a.down += row[ir] ?? 0; a.up += row[it] ?? 0; a.conns += row[ic] ?? 0;
		if (m) a.devices[m] = (a.devices[m] ?? 0) + (row[ir] ?? 0) + (row[it] ?? 0);
	}
	let list = map(values(by), (a) => {
		let top = sort(keys(a.devices), (x, y) => a.devices[y] - a.devices[x]);
		return { name: a.name, down: a.down, up: a.up, conns: a.conns, devices: length(top), top: slice(top, 0, 3) };
	});
	sort(list, (a, b) => (b.down + b.up) - (a.down + a.up));
	return { available: true, period: 'current nlbwmon period', apps: list };
}

// CPU and memory by program, measured over one second.
function ticks() {
	let out = {};
	for (let d in fs.glob('/proc/[0-9]*')) {
		let st = fs.readfile(d + '/stat');
		if (!st) continue;
		// "pid (name) state ...": the name may hold spaces and brackets.
		let close = rindex(st, ')');
		let name = substr(st, index(st, '(') + 1, close - index(st, '(') - 1);
		let f = split(substr(st, close + 2), ' ');
		let rss = +(split(fs.readfile(d + '/statm') ?? '0 0', ' ')[1] ?? 0) * 4096;
		out[fs.basename(d)] = { name, t: +f[11] + +f[12], rss };
	}
	return out;
}
function cpu_total() {
	let f = split(trim(split(fs.readfile('/proc/stat') ?? '', '\n')[0]), /\s+/);
	let sum = 0;
	for (let i = 1; i < length(f); i++) sum += +f[i];
	return { all: sum, idle: +f[4] + +(f[5] ?? 0) };
}

function procs() {
	let a = ticks(), ca = cpu_total();
	sleep(1000);
	let b = ticks(), cb = cpu_total();
	// ucode divides integers as integers: work in floating point.
	let all = (cb.all - ca.all || 1) * 1.0;
	let pct = (x) => int(x * 1000 / all + 0.5) / 10.0;
	let by = {};
	for (let pid, p in b) {
		let g = by[p.name] ??= { name: p.name, cpu: 0, rss: 0, count: 0 };
		g.cpu += max(0, p.t - (a[pid]?.t ?? p.t));
		g.rss += p.rss; g.count++;
	}
	let list = map(values(by), (g) => ({ name: g.name, cpu: pct(g.cpu), memory: g.rss, count: g.count }));
	sort(list, (x, y) => (y.cpu - x.cpu) || (y.memory - x.memory));
	let mem = {};
	for (let line in split(fs.readfile('/proc/meminfo') ?? '', '\n')) {
		let m = match(line, /^(MemTotal|MemAvailable):\s+(\d+)/);
		if (m) mem[m[1]] = +m[2] * 1024;
	}
	return {
		cpu: pct(all - (cb.idle - ca.idle)),
		cores: length(filter(split(fs.readfile('/proc/stat') ?? '', '\n'), (l) => match(l, /^cpu\d/))),
		memory: { total: mem.MemTotal ?? 0, available: mem.MemAvailable ?? 0 },
		processes: slice(list, 0, 25),
	};
}

return { conns, apps, procs };
