// Doorman bufferbloat test and SQM setup.
//
// Bufferbloat is the lag that appears when the line is busy: a download or
// upload fills the modem's buffers and every ping waits behind it. The test
// pings while loading the line in each direction and grades the extra delay
// (A+ to F, like the common online tests). SQM (cake) fixes it by shaping
// traffic a little below the line's speed.
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let system_mod = require('doorman.system');

const LAST = core.RUN + '/bloat.json';
const HISTORY = '/etc/doorman/bloat_history.jsonl';
const LOAD_SECONDS = 10;
const STREAMS = 4;

function grade(ms) {
	if (ms == null) return null;
	if (ms < 5) return 'A+';
	if (ms < 30) return 'A';
	if (ms < 60) return 'B';
	if (ms < 200) return 'C';
	if (ms < 400) return 'D';
	return 'F';
}

function stat_bytes(dev, which) {
	return +(trim(fs.readfile(sprintf('/sys/class/net/%s/statistics/%s_bytes', dev, which)) ?? '0'));
}

// Ping for the load period; returns the average and the worst.
function ping_stats(out) {
	let times = map(match(out, /time=([0-9.]+)/g) ?? [], (m) => +m[1]);
	if (!length(times)) return { avg: null, max: null, n: 0 };
	let s = 0, mx = 0;
	for (let t in times) { s += t; if (t > mx) mx = t; }
	return { avg: s / length(times), max: mx, n: length(times) };
}

// Load one direction with STREAMS transfers for LOAD_SECONDS while pinging.
function loaded(dir, dev, target) {
	let script = core.RUN + '/bloat.sh';
	let n = LOAD_SECONDS;
	// The test server refuses single transfers over 25 MB, so each stream
	// repeats 25 MB transfers until it's stopped.
	let job = dir == 'down'
		? 'uclient-fetch -q -T 20 -O /dev/null "https://speed.cloudflare.com/__down?bytes=25000000"'
		: 'head -c 25000000 /dev/zero | curl -s -m 20 -o /dev/null -X POST -H "Content-Type: application/octet-stream" -T - "https://speed.cloudflare.com/__up"';
	let jobs = '';
	for (let i = 0; i < STREAMS; i++)
		jobs += sprintf('( while :; do %s || sleep 1; done ) >/dev/null 2>&1 &\necho $! >> %s/bloat.pids\n', job, core.RUN);
	fs.writefile(script, sprintf(`
rm -f %s/bloat.pids
%s
sleep 2
ping -c %d -i 1 -W 1 %s
for p in $(cat %s/bloat.pids); do kill $p 2>/dev/null; done
for p in $(ps w | grep "[s]peed.cloudflare.com/__" | awk '{print $1}'); do kill $p 2>/dev/null; done
rm -f %s/bloat.pids
`, core.RUN, jobs, n, target, core.RUN, core.RUN));

	// The first 2 s (ramp-up) are skipped: counters are read when pinging
	// starts and when it ends, so speed and pings cover the same period.
	let which = dir == 'down' ? 'rx' : 'tx';
	let wrap = core.RUN + '/bloat-wrap.sh';
	fs.writefile(wrap, sprintf(`
sh %s > %s/bloat.out 2>&1 &
sleep 2
cat /sys/class/net/%s/statistics/%s_bytes /proc/uptime > %s/bloat.c0
wait
cat /sys/class/net/%s/statistics/%s_bytes /proc/uptime > %s/bloat.c1
`, script, core.RUN, dev, which, core.RUN, dev, which, core.RUN));
	system('sh ' + wrap + ' >/dev/null 2>&1');
	let c0 = split(trim(fs.readfile(core.RUN + '/bloat.c0') ?? ''), '\n');
	let c1 = split(trim(fs.readfile(core.RUN + '/bloat.c1') ?? ''), '\n');
	let p = ping_stats(fs.readfile(core.RUN + '/bloat.out') ?? '');
	let bytes = +c1[0] - +c0[0];
	let secs = +split(c1[1] ?? '0', ' ')[0] - +split(c0[1] ?? '0', ' ')[0];
	for (let f in ['bloat.sh', 'bloat-wrap.sh', 'bloat.out', 'bloat.c0', 'bloat.c1']) fs.unlink(core.RUN + '/' + f);
	return { avg: p.avg, max: p.max, pings: p.n, bps: secs > 0 ? int(bytes * 8 / secs) : null };
}

function sqm_section(c) {
	let found = null;
	c.foreach('sqm', 'queue', (s) => { if (!found) found = s['.name']; });
	return found;
}

// What SQM needs that isn't there yet (a half-finished install leaves
// sqm-scripts without tc or the cake/ifb kernel modules).
// A part counts as there when its package is installed, or its file or
// kernel module is (modules can also be built into the kernel, or live in a
// directory not named like `uname -r`).
function sqm_missing() {
	let kmod = (m, pkg) => core.pkg_installed(pkg) || fs.stat('/sys/module/' + m) ||
		length(fs.glob('/lib/modules/*/' + m + '.ko') ?? []) > 0;
	let out = [];
	if (!fs.stat('/etc/init.d/sqm') && !core.pkg_installed('sqm-scripts')) push(out, 'sqm-scripts');
	if (!fs.stat('/usr/sbin/tc') && !fs.stat('/sbin/tc') && !core.pkg_installed('tc-tiny') && !core.pkg_installed('tc-full'))
		push(out, 'tc-tiny');
	if (!kmod('sch_cake', 'kmod-sched-cake')) push(out, 'kmod-sched-cake');
	if (!kmod('ifb', 'kmod-ifb')) push(out, 'kmod-ifb');
	return out;
}

// Is cake actually shaping that interface right now?
function sqm_running(dev) {
	return !!dev && !!match(core.sh('tc qdisc show dev ' + core.shq(dev) + ' 2>/dev/null'), /cake/);
}

function sqm_status() {
	let missing = sqm_missing();
	let installed = !!fs.stat('/etc/init.d/sqm');
	if (!installed || length(missing)) return { installed: false, package: 'sqm-scripts', missing };
	let c = core.cursor();
	let id = sqm_section(c);
	if (!id) return { installed: true, configured: false };
	let g = (o) => c.get('sqm', id, o);
	let dev = g('interface') ?? '';
	return {
		installed: true, configured: true, id,
		enabled: g('enabled') == '1', interface: dev,
		// sqm-scripts ships an example queue on "eth1", which most routers don't have.
		interface_ok: !!fs.stat('/sys/class/net/' + dev),
		running: sqm_running(dev),
		download: +(g('download') ?? 0), upload: +(g('upload') ?? 0),
		qdisc: g('qdisc') ?? '', script: g('script') ?? '',
	};
}

// Mobile (LTE/5G) and other variable lines do better with cake-autorate.
function variable_line(wan) {
	return wan?.proto in ['qmi', 'ncm', 'mbim', 'modemmanager', '3g', 'wwan'] ||
		match(wan?.interface ?? '', /^(wwan|lte|mobile|usb)/);
}

function test(force) {
	if (core.small() && !force)
		return { error: 'bufferbloat test is off in small-router mode (the router\'s CPU would limit the result)', small: true };
	let wan = system_mod.wan_status();
	if (!wan.up) return { error: 'the internet connection is down' };
	let dev = wan.device;
	if (!dev || !fs.stat('/sys/class/net/' + dev)) return { error: 'can\'t find the internet interface' };
	core.ensure_dir(core.RUN);

	// Ping the first address that answers on this line.
	let target, idle;
	for (let t in core.PING_TARGETS) {
		target = t;
		idle = ping_stats(core.sh('ping -c 6 -i 1 -W 1 ' + t));
		if (idle.avg != null) break;
	}
	if (idle.avg == null) return { error: 'no answer to pings from ' + join(' or ', core.PING_TARGETS) };

	let down = loaded('down', dev, target);
	let up = fs.stat('/usr/bin/curl') ? loaded('up', dev, target) : null;

	let inc = (x) => x?.avg != null ? max(0, x.avg - idle.avg) : null;
	let dinc = inc(down), uinc = inc(up);
	let worst = max(dinc ?? 0, uinc ?? 0);
	let sqm = sqm_status();
	let shaping = sqm.configured && sqm.enabled;

	// Suggested SQM speeds, in kbit/s like sqm-scripts uses.
	let suggest = null;
	if (shaping) {
		if (worst >= 30)
			suggest = { download: int(sqm.download * 0.85), upload: int(sqm.upload * 0.85),
				why: 'SQM is on but lag still rises: lower the limits by about 15%.' };
	} else if (worst >= 5 && down.bps) {
		suggest = { download: int(down.bps * 0.9 / 1000), upload: up?.bps ? int(up.bps * 0.9 / 1000) : null,
			why: 'Turn on SQM (cake) at about 90% of the measured speed.' };
	}

	let res = {
		time: core.now(),
		idle_ms: idle.avg,
		down: { ms: down.avg, max_ms: down.max, increase_ms: dinc, grade: grade(dinc), bps: down.bps },
		up: up ? { ms: up.avg, max_ms: up.max, increase_ms: uinc, grade: grade(uinc), bps: up.bps } : null,
		upload_needs: up ? null : 'curl',
		grade: grade(worst), sqm, suggest,
		autorate_tip: variable_line(wan)
			? 'Mobile or variable line: cake-autorate adjusts SQM to the changing speed (github.com/lynxthecat/cake-autorate).'
			: null,
		note: shaping ? 'SQM is on, so speeds shown are the shaped speeds.' : null,
	};
	core.write_json(LAST, res);
	core.event('bufferbloat', { grade: res.grade, idle_ms: res.idle_ms, down_increase: dinc, up_increase: uinc });
	// Keep a short history (on flash, one line per test) for the graph.
	core.ensure_dir('/etc/doorman');
	let hist = filter(split(fs.readfile(HISTORY) ?? '', '\n'), (l) => length(l));
	push(hist, sprintf('%J', { time: res.time, grade: res.grade, idle_ms: res.idle_ms,
		down_ms: res.down?.ms, up_ms: res.up?.ms, down_bps: res.down?.bps, up_bps: res.up?.bps }));
	fs.writefile(HISTORY, join('\n', slice(hist, -60)) + '\n');
	return res;
}

function last() {
	let r = core.read_json(LAST, null) ?? { none: true };
	r.sqm = sqm_status();       // now, not as it was at the last test
	return r;
}

function history() {
	let out = [];
	for (let l in split(fs.readfile(HISTORY) ?? '', '\n'))
		if (length(l)) { let j = core.parse_json(l, null); if (j) push(out, j); }
	return { tests: out };
}

// Turn SQM on/off or change its speeds. Goes through the 90-second undo so a
// bad setting can't leave the connection broken.
function sqm_set(b) {
	let st = sqm_status();
	if (!st.installed) return { error: 'SQM is not installed', needs: 'sqm-scripts' };
	let down = int(b.download ?? 0), up = int(b.upload ?? 0);
	if (b.enabled !== false && (down < 0 || up < 0 || down > 10000000 || up > 10000000))
		return { error: 'bad speed' };
	let dev = system_mod.wan_status().device;
	return core.apply(['sqm'], ['/etc/init.d/sqm enable', '/etc/init.d/sqm restart'], (c) => {
		let id = sqm_section(c);
		if (!id) {
			if (!dev) return { error: 'can\'t find the internet interface' };
			id = c.add('sqm', 'queue');
			c.set('sqm', id, 'qdisc', 'cake');
			c.set('sqm', id, 'script', 'piece_of_cake.qos');
			c.set('sqm', id, 'qdisc_advanced', '0');
			c.set('sqm', id, 'linklayer', 'none');
		}
		// The example queue sqm-scripts installs points at "eth1": use the
		// real internet interface when the configured one doesn't exist.
		let cur = c.get('sqm', id, 'interface');
		let example = !cur || !fs.stat('/sys/class/net/' + cur);
		if (example) {
			if (!dev) return { error: 'can\'t find the internet interface' };
			c.set('sqm', id, 'interface', dev);
		}
		// Its example speeds (85/10 Mbit) aren't this line's: ask for real ones.
		if (b.enabled !== false && !down && (example || !+(c.get('sqm', id, 'download') ?? 0)))
			return { error: 'set your internet speed first', needs: 'speed' };
		if (b.enabled === false) {
			c.set('sqm', id, 'enabled', '0');
		} else {
			c.set('sqm', id, 'enabled', '1');
			if (down) c.set('sqm', id, 'download', '' + down);
			if (b.upload != null) c.set('sqm', id, 'upload', '' + up);
		}
	});
}

return { test, last, history, sqm_status, sqm_set, grade };
