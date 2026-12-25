// Doorman data limits: a monthly data allowance per device (counted by
// nlbwmon, whose period restarts every month). At 80% the app gets an alert;
// at 100% either another alert or the device is paused until the new month.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

// Flags (warned / hit / paused by us) change a few times a month, so they
// live on flash; the running byte count changes all the time, so it lives
// in RAM.
const FLAGS = '/etc/doorman/limits.json';
const USED = core.RUN + '/limits_used.json';

// Daily limits: nlbwmon counts per month, so "today" is the month's count
// minus where it stood at the start of the day. The day's starting points
// and flags live on flash, written once a day (and when a limit is hit).
const DAY = '/etc/doorman/limits_day.json';

function today_key() { let t = localtime(); return sprintf('%04d-%02d-%02d', t.year, t.mon, t.mday); }

function total(b) { return (b?.down ?? 0) + (b?.up ?? 0); }

// Today's state, starting a new day when the date changed.
function day_state(u) {
	let st = core.read_json(DAY, null);
	if (st?.day == today_key()) return st;
	let dev = require('doorman.devices');
	// A new day: let devices paused by yesterday's limit back on.
	let monthly = core.read_json(FLAGS, {});
	for (let mac, f in st?.flags ?? {})
		if (f.paused && !monthly[mac]?.paused_by_limit && dev.set_fields(mac, { paused: false }).ok) core.event('data_day_reset', { mac });
	let base = {};
	for (let mac, b in u.counted ?? {}) base[mac] = total(b);
	st = { day: today_key(), base, flags: {} };
	core.ensure_dir('/etc/doorman');
	core.write_json(DAY, st);
	return st;
}

// Bytes each device used today (devices not counted at the start of the day
// had used nothing yet; a counter that went down means a new month). A device
// that changed its MAC has a counter for each of them.
function used_today(st, u) {
	let out = {};
	for (let mac, b in u.counted ?? {}) {
		let now = total(b), base = st.base?.[mac] ?? 0, d = u.moved[mac] ?? mac;
		out[d] = (out[d] ?? 0) + (now >= base ? now - base : now);
	}
	return out;
}

function check_days(dev, u, list) {
	let st = day_state(u), today = used_today(st, u);
	let changed = false;
	for (let d in list) {
		if (!d.day_limit) continue;
		let used = today[d.mac] ?? 0;
		let cap = d.day_limit.mb * 1048576;
		let f = st.flags[d.mac] ?? {};
		if (f.cap != null && f.cap != cap) {
			if (f.paused && used < cap) dev.set_fields(d.mac, { paused: false });
			f = {};
		}
		if (f.cap != cap) { f.cap = cap; changed = true; }
		if (used >= cap * 0.8 && !f.warned) {
			f.warned = true; changed = true;
			core.event('data_day_80', { mac: d.mac, name: d.name || d.hostname, used, cap });
		}
		if (used >= cap && !f.hit) {
			f.hit = true; changed = true;
			if (d.day_limit.action == 'pause' && !d.paused) { dev.set_fields(d.mac, { paused: true }); f.paused = true; }
			core.event('data_day_limit', { mac: d.mac, name: d.name || d.hostname, used, cap, paused: !!f.paused });
		}
		st.flags[d.mac] = f;
	}
	if (changed) core.write_json(DAY, st);
}

function check() {
	let dev = require('doorman.devices');
	let all = dev.list();
	let limited = filter(all, (d) => d.limit);
	let daily = filter(all, (d) => d.day_limit);
	// The day's starting points are needed for "data today" even without limits.
	let new_day = core.read_json(DAY, null)?.day != today_key();
	if (!length(limited) && !length(daily) && !new_day) return;
	let u = dev.usage(true);
	if (!u.available) return;
	check_days(dev, u, daily);
	if (!length(limited)) return;
	let flags = core.read_json(FLAGS, {});
	let last = core.read_json(USED, {});
	let flags_changed = false;
	for (let d in limited) {
		let b = u.bytes[d.mac] ?? { down: 0, up: 0 };
		let used = b.down + b.up;
		let cap = d.limit.mb * 1048576;
		let s = flags[d.mac] ?? {};
		// A new month: the counter went down. Clear flags, undo our pause.
		if (last[d.mac] != null && used < last[d.mac] && length(keys(s))) {
			if (s.paused_by_limit) {
				dev.set_fields(d.mac, { paused: false });
				core.event('data_reset', { mac: d.mac, name: d.name || d.hostname });
			}
			s = {};
			flags_changed = true;
		}
		// The limit was changed: start over (and let it back on if now under).
		if (s.cap != null && s.cap != cap) {
			if (s.paused_by_limit && used < cap) dev.set_fields(d.mac, { paused: false });
			s = {};
			flags_changed = true;
		}
		if (s.cap != cap) { s.cap = cap; flags_changed = true; }
		if (used >= cap * 0.8 && !s.warned) {
			s.warned = true; flags_changed = true;
			core.event('data_80', { mac: d.mac, name: d.name || d.hostname, used, cap });
		}
		if (used >= cap && !s.hit) {
			s.hit = true; flags_changed = true;
			if (d.limit.action == 'pause' && !d.paused) {
				dev.set_fields(d.mac, { paused: true });
				s.paused_by_limit = true;
			}
			core.event('data_limit', { mac: d.mac, name: d.name || d.hostname, used, cap, paused: !!s.paused_by_limit });
		}
		flags[d.mac] = s;
		last[d.mac] = used;
	}
	core.write_json(USED, last);
	if (flags_changed) { core.ensure_dir('/etc/doorman'); core.write_json(FLAGS, flags); }
}

// Every device with a limit, with this month's use.
function list() {
	let dev = require('doorman.devices');
	let u = dev.usage();
	let out = [];
	for (let d in dev.list()) {
		if (!d.limit) continue;
		let b = u.bytes?.[d.mac] ?? { down: 0, up: 0 };
		push(out, { mac: d.mac, name: d.name || d.hostname || d.mac, limit_mb: d.limit.mb, action: d.limit.action,
			used: b.down + b.up, paused: d.paused });
	}
	return { available: !!u.available, limits: out };
}

// Data used today, per device and in total (for Home and the device menu).
function today() {
	let u = require('doorman.devices').usage(true);
	if (!u.available) return { available: false };
	let st = day_state(u), per = used_today(st, u), sum = 0;
	for (let mac, n in per) sum += n;
	return { available: true, day: st.day, total: sum, devices: per };
}

// A device has a new MAC: which alerts it had, and whether a limit paused it,
// go along. The old MAC's stay, in case the move is undone.
function move(from, to) {
	let hand = (all) => {
		if (!all) return false;
		if (all[from] == null) delete all[to]; else all[to] = all[from];
		return true;
	};
	let flags = core.read_json(FLAGS, null), used = core.read_json(USED, null), day = core.read_json(DAY, null);
	if (hand(flags)) core.write_json(FLAGS, flags);
	if (hand(used)) core.write_json(USED, used);
	if (hand(day?.flags)) core.write_json(DAY, day);
}

return { check, list, today, move };
