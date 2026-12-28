// Doorman weekly report: the last 7 days in a few numbers. The app gets it
// every Sunday evening as an event, and can ask for it at any time.
'use strict';

let core = require('doorman.core');

const SENT = '/etc/doorman/weekly.json';
const DAYS = '/etc/doorman/ping_days.json';
const DAYS_RAM = core.RUN + '/ping_days.json';
const KEEP_EVERY = 6 * 3600;
const HOUR = 18;

let fs = require('fs');

function pings() { return core.read_json(DAYS_RAM, null) ?? core.read_json(DAYS, {}); }

// Called by the health check for every minute with an answer: the sum and
// count of ping times per day (the minutes themselves are kept for 48 h only).
function ping(ms) {
	let d = pings(), k = require('doorman.history').day_key(core.now());
	let b = d[k] ??= [0, 0];
	b[0] += ms; b[1]++;
	let days = sort(keys(d));
	for (let i = 0; i < length(days) - 8; i++) delete d[days[i]];
	core.write_json(DAYS_RAM, d);
	let st = fs.stat(DAYS);
	if (!st || core.now() - st.mtime > KEEP_EVERY) { core.ensure_dir('/etc/doorman'); core.write_json(DAYS, d); }
}

function report() {
	let now = core.now(), h = require('doorman.history').get(null, 7), names = {}, fresh = [];
	for (let d in require('doorman.devices').list()) {
		names[d.mac] = d.name || d.hostname || d.mac;
		if (d.first_seen > now - 7 * 86400) push(fresh, names[d.mac]);
	}
	let down = 0, up = 0;
	for (let d in h.days ?? []) { down += d.down; up += d.up; }
	let o = require('doorman.outages').list(), sum = 0, n = 0, p = pings();
	for (let i = 0; i < 7; i++) { let b = p[require('doorman.history').day_key(now - i * 86400)]; if (b) { sum += b[0]; n += b[1]; } }
	return {
		time: now, counted: !!h.available, down, up,
		top: map(slice(h.top_month ?? [], 0, 5), (t) => ({ mac: t.mac, name: names[t.mac] ?? t.mac, bytes: t.down + t.up })),
		outages: { on: o.on, ...o.week }, new_devices: fresh, avg_ping: n ? sum / n : null,
		children: require('doorman.screen').week(now),
	};
}

// Called by the watcher every loop: Sunday from HOUR on, once. The first
// Sunday counts too, however short the week was.
let next = 0;
function tick() {
	let now = core.now();
	if (now < next) return;
	next = now + 60;
	let l = localtime(now), wday = l.wday == 0 ? 7 : l.wday;
	if (wday != 7 || l.hour < HOUR) return;
	let day = require('doorman.history').day_key(now);
	if (core.read_json(SENT, {}).day == day) return;
	core.ensure_dir('/etc/doorman');
	core.write_json(SENT, { day });
	core.event('weekly_report', report());
}

return { ping, report, tick };
