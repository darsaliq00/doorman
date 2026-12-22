// Doorman diagnostics run from the router (TR-069 style IPPing, TraceRoute,
// download/upload tests).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

function host_ok(h) { return match('' + h, /^[A-Za-z0-9.:-]{1,253}$/); }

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
		let m = match(line, /^\s*([0-9]+)\s+(.*)$/);
		if (!m) continue;
		let ip = match(m[2], /([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/);
		let times = map(match(m[2], /([0-9.]+) ms/g) ?? [], (x) => +x[1]);
		push(hops, { hop: +m[1], ip: ip ? ip[1] : '*', ms: times });
	}
	return { host, hops, output: out };
}

// Speed test against Cloudflare's speed endpoints, measured on the router
// itself, so it shows the line's speed regardless of WiFi.
function speedtest(force) {
	// Small routers' CPUs can't push full line speed through a test running on
	// the router itself, so the result would be wrong (and the router busy).
	if (core.small() && !force)
		return { error: 'speed test is off in small-router mode (the router\'s CPU would limit the result)', small: true };
	let dl_bytes = 25000000, ul_bytes = 8000000;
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
	return res;
}

return { ping, traceroute, speedtest };
