// Doorman diagnostics run from the router (TR-069 style IPPing, TraceRoute,
// download/upload tests).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const SPEEDS = '/etc/doorman/speeds.json', KEEP = 200;
const DOWN_BYTES = 25000000, UP_BYTES = 8000000;      // what one test uses

function host_ok(h) { return match('' + h, /^[A-Za-z0-9.:-]{1,253}$/s); }

function ping(host, count) {
	if (!host_ok(host)) return { error: 'bad host' };
	count = min(max(int(count ?? 10), 1), 50);
	let out = core.sh(sprintf('ping -c %d -W 2 %s', count, core.shq(host)));
	let loss = match(out, /([0-9]+)% packet loss/);
	let rtt = match(out, /= ([0-9.]+)\/([0-9.]+)\/([0-9.]+)/);
	return {
		host, sent: count, loss: loss ? +loss[1] : 100,
		min: rtt ? +rtt[1] : null, avg: rtt ? +rtt[2] : null, max: rtt ? +rtt[3] : null,
		output: out,
	};
}

function traceroute(host) {
	if (!host_ok(host)) return { error: 'bad host' };
	let out = core.sh(sprintf('traceroute -n -w 2 -q 2 -m 20 %s', core.shq(host)));
	let hops = [];
	for (let line in split(out, '\n')) {
		let m = match(line, /^\s*([0-9]+)\s+(.*)$/s);
		if (!m) continue;
		let ip = match(m[2], /([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/);
		let times = map(match(m[2], /([0-9.]+) ms/g) ?? [], (x) => +x[1]);
		push(hops, { hop: +m[1], ip: ip ? ip[1] : '*', ms: times });
	}
	return { host, hops, output: out };
}

// Speed test against Cloudflare's speed endpoints, measured on the router
// itself, so it shows the line's speed regardless of WiFi.
function speedtest(force, auto) {
	// Small routers' CPUs can't push full line speed through a test running on
	// the router itself, so the result would be wrong (and the router busy).
	if (core.small() && !force)
		return { error: 'speed test is off in small-router mode (the router\'s CPU would limit the result)', small: true };
	let dl_bytes = DOWN_BYTES, ul_bytes = UP_BYTES;
	let t0 = core.mono();
	let ok = system(sprintf('uclient-fetch -q -T 30 -O /dev/null "https://speed.cloudflare.com/__down?bytes=%d"', dl_bytes)) == 0;
	let t1 = core.mono();
	let down = ok && t1 > t0 ? int(dl_bytes * 8 / (t1 - t0)) : null;

	let f = core.RUN + '/ul.bin';
	core.ensure_dir(core.RUN);
	system(sprintf('head -c %d /dev/urandom > %s', ul_bytes, f));
	// The upload test needs curl (uclient-fetch's uploads are refused by the
	// test server); the app offers to install it when missing.
	let up = null, needs = null;
	if (fs.stat('/usr/bin/curl')) {
		let t2 = core.mono();
		ok = system(sprintf('curl -s -m 30 -o /dev/null -X POST --data-binary @%s "https://speed.cloudflare.com/__up"', f)) == 0;
		let t3 = core.mono();
		up = ok && t3 > t2 ? int(ul_bytes * 8 / (t3 - t2)) : null;
	} else {
		needs = 'curl';
	}
	fs.unlink(f);

	let p;
	for (let t in core.PING_TARGETS) { p = ping(t, 10); if (p.loss < 100) break; }
	let res = { down_bps: down, up_bps: up, upload_needs: needs, ping_ms: p.avg, loss: p.loss, time: core.now() };
	fs.writefile(core.RUN + '/speedtest.json', sprintf('%J', res));
	core.event('speedtest', res);
	if (down) {
		let log = core.read_json(SPEEDS, []);
		push(log, { time: res.time, down, up, ping: p.avg, ...(auto ? { auto: true } : {}) });
		core.ensure_dir('/etc/doorman');
		core.write_json(SPEEDS, slice(log, -KEEP));
	}
	return res;
}

// The results so far, and whether the router measures by itself every night
// (one of the schedules, sched.uc).
function speed_schedule() {
	let s = null;
	core.cursor().foreach('doorman', 'schedule', (x) => { if (x.action == 'speed_test') s ??= x; });
	return s;
}

function speeds() {
	let s = speed_schedule();
	return { on: !!s && s.enabled != '0', time: s?.time ?? '04:10', entries: core.read_json(SPEEDS, []), megabytes: int((DOWN_BYTES + UP_BYTES) / 1000000),
		can: !core.small() && !require('doorman.mode').behind(), upload_needs: fs.stat('/usr/bin/curl') ? null : 'curl' };
}

// f: { on, time } or { clear: true }
function speeds_set(f) {
	f ??= {};
	if (f.clear) { fs.unlink(SPEEDS); return { ok: true }; }
	let sched = require('doorman.sched'), s = speed_schedule();
	if (f.on && core.small()) return { error: 'speed test is off in small-router mode (the router\'s CPU would limit the result)' };
	if (f.on && require('doorman.mode').behind()) return { error: 'the main router has the internet connection: test it there' };
	let time_ = f.time ?? s?.time ?? '04:10';
	if (!match('' + time_, /^([01][0-9]|2[0-3]):[0-5][0-9]$/s)) return { error: 'time must be HH:MM' };
	if (s && f.on && s.time == time_) return sched.set_enabled(s['.name'], true);
	if (s) sched.del(s['.name']);
	return f.on ? sched.add('speed_test', time_, '1234567') : { ok: true };
}

return { ping, traceroute, speedtest, speeds, speeds_set };
