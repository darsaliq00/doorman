// Doorman usage hours: how many minutes of each hour a device was online,
// for the last 7 days. Kept in RAM, with a copy on flash at most every 6 hours.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/online.json';
const KEEP = '/etc/doorman/online.json';
const KEEP_EVERY = 6 * 3600;
const EVERY = 300;
const DAYS = 7;

function load() { return core.read_json(FILE, null) ?? core.read_json(KEEP, {}); }

function day_key(t) { return require('doorman.history').day_key(t); }

// Called by the watcher every loop; does its work every EVERY seconds.
let last = 0;
function tick() {
	let now = core.now();
	if (now - last < EVERY && now >= last) return;
	last = now;
	let h = load(), hour = localtime(now).hour, day = h[day_key(now)] ??= {};
	for (let d in require('doorman.devices').list()) {
		if (!d.online) continue;
		let mins = day[d.mac] ??= [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
		mins[hour] = min(mins[hour] + EVERY / 60, 60);
	}
	let k = sort(keys(h));
	for (let i = 0; i < length(k) - DAYS; i++) delete h[k[i]];
	core.ensure_dir(core.RUN);
	core.write_json(FILE, h);
	let st = fs.stat(KEEP);
	if (!st || now - st.mtime > KEEP_EVERY) { core.ensure_dir('/etc/doorman'); core.write_json(KEEP, h); }
}

// One device's last 7 days, oldest first; hours: minutes online in each hour,
// or null for a day that wasn't counted.
function get(mac) {
	let h = load(), now = core.now(), l = localtime(now), noon = now - (l.hour - 12) * 3600, days = [];
	let moved = require('doorman.devices').moved();
	// With the minutes under its earlier MACs.
	let pick = (day) => {
		let out = [];
		for (let m, mins in day) if ((moved[m] ?? m) == mac)
			out = length(out) ? map(out, (x, i) => min(x + mins[i], 60)) : mins;
		return out;
	};
	for (let i = DAYS - 1; i >= 0; i--) {
		let t = noon - i * 86400, day = h[day_key(t)];
		push(days, { t, hours: day ? pick(day) : null });
	}
	return { days };
}

return { tick, get };
