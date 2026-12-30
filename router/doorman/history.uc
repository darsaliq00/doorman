// Doorman data history: how much each device downloaded and uploaded per hour
// (two days) and per day (two months), for the graphs. Counted from nlbwmon's
// running totals every few minutes. Kept in RAM, with a copy on flash at most
// every 6 hours.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/history.json';
const KEEP = '/etc/doorman/history.json';
const KEEP_EVERY = 6 * 3600;
const EVERY = 300;
const HOURS = 48;
const DAYS = 62;

function load() {
	let h = core.read_json(FILE, null) ?? core.read_json(KEEP, {});
	h.prev ??= {}; h.hours ??= {}; h.days ??= {};
	return h;
}

function day_key(t) { let d = localtime(t); return sprintf('%04d-%02d-%02d', d.year, d.mon, d.mday); }

function add(bucket, mac, down, up) {
	let b = bucket[mac] ??= [0, 0];
	b[0] += down; b[1] += up;
}

function trim_to(obj, n) {
	let k = sort(keys(obj));
	for (let i = 0; i < length(k) - n; i++) delete obj[k[i]];
}

// Called by the watcher every loop; does its work every EVERY seconds.
let last = 0;
function tick() {
	let now = core.now();
	if (now - last < EVERY && now >= last) return;
	last = now;
	if (core.small()) return;
	let u = require('doorman.devices').usage(true);
	if (!u.available || !length(u.counted)) return;
	let h = load(), first = !length(h.prev);
	let hour = h.hours['' + int(now / 3600)] ??= {}, day = h.days[day_key(now)] ??= {};
	for (let mac, b in u.counted) {
		let p = h.prev[mac];
		// The very first reading is only a starting point. A counter that went
		// down started again (a new month, or a restart).
		let d = first ? 0 : p && b.down >= p[0] ? b.down - p[0] : b.down;
		let up = first ? 0 : p && b.up >= p[1] ? b.up - p[1] : b.up;
		let who = u.moved[mac] ?? mac;
		if (d > 0 || up > 0) { add(hour, who, d, up); add(day, who, d, up); }
		h.prev[mac] = [b.down, b.up];
	}
	trim_to(h.hours, HOURS);
	trim_to(h.days, DAYS);
	core.ensure_dir(core.RUN);
	core.write_json(FILE, h);
	let st = fs.stat(KEEP);
	if (!st || now - st.mtime > KEEP_EVERY) { core.ensure_dir('/etc/doorman'); core.write_json(KEEP, h); }
}

// One device's history, or everyone's together without a mac. The lists have
// no gaps: hours and days without data are 0.
// days: how many days back (1 to 60; 30 by default).
function get(mac, ndays) {
	ndays = min(max(int(ndays) || 30, 1), 60);
	if (core.small()) return { available: false, small: true };
	if (!fs.stat('/usr/sbin/nlbw')) return { available: false };
	let h = load(), now = core.now(), moved = require('doorman.devices').moved();
	// With a mac, its earlier MACs count too.
	let pick = (b) => {
		let s = [0, 0];
		for (let m, v in b ?? {}) if (!mac || (moved[m] ?? m) == mac) { s[0] += v[0]; s[1] += v[1]; }
		return s;
	};
	let hours = [], days = [];
	for (let i = 23; i >= 0; i--) {
		let k = int(now / 3600) - i, v = pick(h.hours['' + k]);
		push(hours, { t: k * 3600, down: v[0], up: v[1] });
	}
	// Noon, so a clock change never skips or repeats a day.
	let l = localtime(now), noon = now - (l.hour - 12) * 3600;
	for (let i = ndays - 1; i >= 0; i--) {
		let t = noon - i * 86400, v = pick(h.days[day_key(t)]);
		push(days, { t, down: v[0], up: v[1] });
	}
	let out = { available: true, hours, days, since: sort(keys(h.days))[0] ?? null };
	if (!mac) {
		// Who used the most in those days and today.
		let sum = {}, today = {};
		for (let d in days) for (let m, v in h.days[day_key(d.t)] ?? {}) add(sum, moved[m] ?? m, v[0], v[1]);
		for (let m, v in h.days[day_key(now)] ?? {}) add(today, moved[m] ?? m, v[0], v[1]);
		let rows = (o) => slice(sort(map(keys(o), (m) => ({ mac: m, down: o[m][0], up: o[m][1] })),
			(a, b) => (b.down + b.up) - (a.down + a.up)), 0, 20);
		out.top_month = rows(sum);
		out.top_today = rows(today);
	}
	return out;
}

// For some devices, down and up per day: { mac: [[down, up], …] }, oldest first,
// today last.
function days_of(macs, n) {
	let h = load(), now = core.now(), moved = require('doorman.devices').moved(), out = {};
	for (let m in macs) out[m] = [];
	let l = localtime(now), noon = now - (l.hour - 12) * 3600;
	for (let i = n - 1; i >= 0; i--) {
		for (let m in macs) push(out[m], [0, 0]);
		for (let m, v in h.days[day_key(noon - i * 86400)] ?? {}) {
			let to = out[moved[m] ?? m];
			if (to) { to[-1][0] += v[0]; to[-1][1] += v[1]; }
		}
	}
	return out;
}

// What every device used on some days ("2026-12-01" to "2026-12-31"), in bytes.
function between(from, to) {
	if (core.small()) return { available: false, small: true };
	if (!fs.stat('/usr/sbin/nlbw')) return { available: false };
	let h = load(), moved = require('doorman.devices').moved(), used = {};
	for (let day, b in h.days) if (day >= from && day <= to)
		for (let m, v in b) { let who = moved[m] ?? m; used[who] = (used[who] ?? 0) + v[0] + v[1]; }
	return { available: true, used, since: sort(keys(h.days))[0] ?? null };
}

return { tick, get, day_key, days_of, between };
