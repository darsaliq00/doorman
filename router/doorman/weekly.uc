// Doorman weekly report: the last 7 days in a few numbers. The app gets it
// every Sunday evening as an event, and can ask for it at any time. Also the
// short summary every morning, for who picked it as an alert (push.uc).
'use strict';

let core = require('doorman.core');

const SENT = '/etc/doorman/weekly.json';
const DAYS = '/etc/doorman/ping_days.json';
const DAYS_RAM = core.RUN + '/ping_days.json';
const KEEP_EVERY = 6 * 3600;
const HOUR = 18, MORNING = 7, NOON = 12;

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

// Yesterday, for the morning.
function daily() {
	let now = core.now(), l = localtime(now), before = now - (l.hour - 12) * 3600 - 86400;
	let h = require('doorman.history').get(null, 2), y = h.days?.[0], p = pings()[require('doorman.history').day_key(before)];
	let o = require('doorman.outages').list(), n = 0, secs = 0, fresh = [], wait = 0, bad = [];
	for (let e in [...o.entries, ...(o.current ? [{ ...o.current, end: now }] : [])]) if (e.end > now - 86400) { n++; secs += e.end - max(e.start, now - 86400); }
	for (let d in require('doorman.devices').list()) {
		if (d.first_seen > now - 86400) push(fresh, d.name || d.hostname || d.mac);
		if (d.state == 'pending') wait++;
	}
	try { bad = map(require('doorman.status').status({ role: 'owner', perms: [] }, false).problems ?? [], (x) => x.title); } catch (e) {}
	return { time: now, holiday: require('doorman.holiday').on(), counted: !!h.available, down: y?.down ?? 0, up: y?.up ?? 0, top: [], outages: { on: o.on, count: n, seconds: secs },
		new_devices: fresh, avg_ping: p?.[1] ? p[0] / p[1] : null, waiting: wait, problems: bad };
}

// The report or the summary as text. Nothing about children: that is only in the app.
function text(d) {
	let p = require('doorman.push'), out = [], some = (l) => join(', ', slice(l, 0, 5)) + (length(l) > 5 ? sprintf(' and %d more', length(l) - 5) : '');
	if (d.counted) push(out, sprintf('Data: %s down, %s up', p.size_text(d.down), p.size_text(d.up)));
	if (length(d.top)) push(out, 'Most: ' + join(', ', map(slice(d.top, 0, 3), (t) => t.name + ' ' + p.size_text(t.bytes))));
	if (d.outages?.on) push(out, d.outages.count ? sprintf(d.outages.count == 1 ? 'Internet down: once, %s' : 'Internet down: %d times, together %s', ...(d.outages.count == 1 ? [] : [d.outages.count]), p.length_text(d.outages.seconds)) : 'Internet: no outage');
	if (d.avg_ping) push(out, sprintf('Average ping: %.0f ms', d.avg_ping));
	if (length(d.new_devices)) push(out, (d.holiday ? 'New devices, blocked: ' : 'New devices: ') + some(d.new_devices));
	if (d.waiting) push(out, d.waiting == 1 ? '1 device waits for your answer' : d.waiting + ' devices wait for your answer');
	if (length(d.problems)) push(out, 'To look at: ' + some(d.problems));
	return length(out) ? join('\n', out) : 'Nothing to report.';
}

// Called by the watcher every loop: Sunday from HOUR on, once. The first
// Sunday counts too, however short the week was.
let next = 0;
function tick() {
	let now = core.now();
	if (now < next) return;
	next = now + 60;
	let l = localtime(now), wday = l.wday == 0 ? 7 : l.wday, day = require('doorman.history').day_key(now);
	if (l.hour >= MORNING && l.hour < NOON) {
		let f = require('doorman.push').conf(core.cursor()), was = f.on && ('daily' in f.events || require('doorman.holiday').on()) ? core.read_json(SENT, {}) : null;
		if (was && was.daily != day) {
			core.ensure_dir('/etc/doorman');
			core.write_json(SENT, { ...was, daily: day });
			core.event('daily_summary', daily());
		}
	}
	if (wday != 7 || l.hour < HOUR) return;
	let was = core.read_json(SENT, {});
	if (was.day == day) return;
	core.ensure_dir('/etc/doorman');
	core.write_json(SENT, { ...was, day });
	core.event('weekly_report', report());
}

return { ping, report, daily, text, tick };
