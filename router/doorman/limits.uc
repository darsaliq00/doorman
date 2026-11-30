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

function check() {
	let dev = require('doorman.devices');
	let limited = filter(dev.list(), (d) => d.limit);
	if (!length(limited)) return;
	let u = dev.usage();
	if (!u.available) return;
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

return { check, list };
