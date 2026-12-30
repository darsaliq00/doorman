// Router status: processor, memory, storage, temperature and what's wrong, for
// the card at the top of the app's Router tab and the page behind it. Also what
// is on right now, for the rows of that tab, so the app asks once for all.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let sys = require('doorman.system');

function num(path) { return +(trim(fs.readfile(path) ?? '') || 0); }

// Jiffies since the start: of the whole processor, and with procs of every program.
function sample(procs) {
	let f = split(trim(split(fs.readfile('/proc/stat') ?? '', '\n')[0] ?? ''), / +/);
	let total = 0;
	for (let i = 1; i <= 8; i++) total += +(f[i] ?? 0);
	let r = { total, idle: +(f[4] ?? 0) + +(f[5] ?? 0), procs: {} };
	if (procs)
		for (let p in fs.glob('/proc/[0-9]*/stat')) {
			let m = match(fs.readfile(p) ?? '', /^([0-9]+) \((.*)\) [A-Za-z] (.*)$/);     // gone meanwhile: no match
			if (!m) continue;
			let x = split(m[3], ' ');
			r.procs[m[1]] = { name: m[2], time: +x[10] + +x[11], pages: +x[20] };
		}
	return r;
}

function cores() { return length(fs.glob('/sys/devices/system/cpu/cpu[0-9]*')) || 1; }

// Free space for settings and packages. On most routers / is the flash's writable part.
function storage() {
	let m = match(core.sh('df -k / | tail -n 1'), / ([0-9]+) +([0-9]+) +([0-9]+) +[0-9]+%/);
	return m ? { total: +m[1] * 1024, free: +m[3] * 1024 } : null;
}

// What needs a look, the worst first: { level: bad|warn, title, detail }.
function problems(s) {
	let out = [];
	let add = (level, title, detail) => push(out, { level, title, detail });
	let pct = (part, all) => all > 0 ? part * 100 / all : 100;
	let mb = (b) => b >= 10485760 ? sprintf('%d MB', b / 1048576) : sprintf('%.1f MB', b / 1048576.0);

	let rules = require('doorman.devices').rules_error();
	if (rules) add('bad', "Doorman's rules aren't loaded", 'Pauses, blocks and limits may not work. Restart the router; if it stays, send diagnostics.');
	if (!s.wan.up) add('bad', 'No internet connection', 'The router has no way to the internet right now.');
	let d = s.storage;
	if (d && d.free < 20971520) {
		if (pct(d.free, d.total) < 3) add('bad', 'Storage is almost full', mb(d.free) + ' free. Settings may not be saved. Remove packages you don\'t need.');
		else if (pct(d.free, d.total) < 10) add('warn', 'Little storage left', mb(d.free) + ' free for packages and settings.');
	}
	let m = pct(s.memory.available, s.memory.total);
	if (m < 4) add('bad', 'Memory is almost full', mb(s.memory.available) + ' free. Programs may be stopped. A restart helps for a while.');
	else if (m < 8) add('warn', 'Little memory left', mb(s.memory.available) + ' free.');
	if (s.temperature != null && s.temperature >= 90)
		add(s.temperature >= 100 ? 'bad' : 'warn', 'The router is hot', sprintf('%d °C. Give it some air, away from other warm devices.', s.temperature));
	if (s.load / s.cores > 1.5) add('warn', 'The router is very busy', 'For at least 15 minutes, with more work than it can do at once.');
	if (s.connections.max > 0 && pct(s.connections.now, s.connections.max) > 85)
		add('warn', 'Many open connections', sprintf('%d of %d. When it is full, new ones fail.', s.connections.now, s.connections.max));
	if (core.now() < 1704067200) add('warn', "The router's clock is wrong", 'Schedules and secure sites need the right time. It is set over the internet.');
	return sort(out, (a, b) => (a.level == 'bad' ? 0 : 1) - (b.level == 'bad' ? 0 : 1));
}

// One part that fails must not take the whole status with it.
function attempt(f) { try { return f(); } catch (e) { return null; } }

// What's on, for the rows of the Router tab.
function features(who) {
	let c = core.cursor(), fo = attempt(() => require('doorman.failover').status());
	let vpn = attempt(() => require('doorman.vpn').status().profiles) ?? [];
	let dd = attempt(() => require('doorman.ddns').status());
	let users = 0, through = 0;
	for (let v in vpn) through += v.devices;
	c.foreach('doorman', 'user', () => { users++; });
	return {
		failover: fo ? { supported: fo.supported, on: !!fo.on, active: fo.active ?? null, ready: !!fo.backup?.ok } : null,
		vpn: { count: length(vpn), on: length(filter(vpn, (v) => v.on)), connected: length(filter(vpn, (v) => v.connected)),
			devices: through },
		ddns: dd ? { on: !!dd.on, host: dd.host, error: dd.error } : null,
		networks: attempt(() => length(require('doorman.networks').list().networks)),
		ports: attempt(() => { let l = require('doorman.jacks').status(true); return { mode: l.mode, count: length(l.ports), up: length(filter(l.ports, (p) => p.up)), trouble: length(filter(l.ports, (p) => p.trouble && p.trouble.level != 'info')) }; }),
		dns: attempt(() => { let d = require('doorman.dns').status(true); return { via: d.via, provider: d.provider, encrypted: d.encrypted }; }),
		speed_test: attempt(() => { let s = require('doorman.diag').speeds(); return { on: s.on, last: s.entries[-1] ?? null }; }),
		schedules: attempt(() => length(filter(require('doorman.sched').list().schedules, (s) => s.enabled))),
		people: who?.role == 'owner' ? users : null,
		holiday: attempt(() => { let h = require('doorman.holiday').status(); return { on: h.on, until: h.until }; }),
		cast: attempt(() => map(filter(require('doorman.cast').status().networks, (n) => n.on), (n) => n.name)),
		watch: attempt(() => { let d = require('doorman.dhcpwatch').status(); return { odd: core.cursor().get('doorman', 'odd', 'on') == '1', dhcp: d.on && d.can, second: length(filter(d.found, (x) => !x.ok)) }; }),
	};
}

function status(who, full) {
	let a = sample(full);
	sleep(full ? 700 : 200);
	let b = sample(full), i = sys.info(), n = cores();
	let time = max(b.total - a.total, 1);
	let s = {
		model: i.model, firmware: i.firmware, kernel: i.kernel, uptime: i.uptime, wan: i.wan, temperature: i.temperature,
		cores: n, cpu: max(0, min(100, int((time - (b.idle - a.idle)) * 100 / time + 0.5))), load: i.load[2] ?? 0, loads: i.load,
		memory: { total: i.memory.total ?? 0, available: i.memory.available ?? 0 },
		storage: storage(),
		connections: { now: num('/proc/sys/net/netfilter/nf_conntrack_count'), max: num('/proc/sys/net/netfilter/nf_conntrack_max') },
	};
	s.problems = problems(s);
	if (!full) { s.features = features(who); return s; }

	// The busiest programs; of one name together. A page is 4 KB on most routers, but not on all.
	let page = +trim(core.sh('getconf PAGESIZE 2>/dev/null')) || 4096, by = {};
	for (let pid, p in b.procs) {
		let x = by[p.name] ??= { name: p.name, cpu: 0, memory: 0 };
		x.cpu += (p.time - (a.procs[pid]?.time ?? p.time)) * 100.0 / time;
		x.memory += p.pages * page;
	}
	let all = values(by);
	s.programs = {
		cpu: map(filter(slice(sort(all, (x, y) => y.cpu - x.cpu), 0, 5), (x) => x.cpu >= 0.5), (x) => ({ name: x.name, cpu: int(x.cpu * 10 + 0.5) / 10.0 })),
		memory: map(slice(sort(all, (x, y) => y.memory - x.memory), 0, 5), (x) => ({ name: x.name, memory: x.memory })),
	};
	return s;
}

return { status, problems, sample };
