// A camera, plug or speaker that suddenly uploads far more than it ever does:
// maybe somebody else uses it. The owner picks the devices, because phones and
// computers upload a lot now and then (photos, backups) and mean nothing by it.
//
// What is normal comes from the data history (history.uc): the biggest day of
// the last two weeks. Nothing is looked into, only counted.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/odd.json';
const EVERY = 300, DAYS = 14, NEED = 3;            // days to learn before it says anything
const TIMES = 3, LEAST = 50 * 1048576;             // three times the biggest day, and 50 MB at least
const MOST = 64;

function as_list(x) { return type(x) == 'array' ? x : x ? [x] : []; }

function conf(c) { return { on: c.get('doorman', 'odd', 'on') == '1', macs: as_list(c.get('doorman', 'odd', 'mac')) }; }

// days: [[down, up], …], the last one is today. Returns { known, usual, limit, today, odd }.
function judge(days) {
	let before = filter(slice(days, 0, -1), (d) => d[0] + d[1] > 0), usual = 0, today = days[-1]?.[1] ?? 0;
	for (let d in before) usual = max(usual, d[1]);
	let limit = max(LEAST, usual * TIMES), known = length(before);
	return { known, usual, limit, today, odd: known >= NEED && today > limit };
}

// Called by the watcher every loop.
let next = 0;
function tick() {
	let now = core.mono();
	if (now < next) return;
	next = now + EVERY;
	let f = conf(core.cursor());
	if (!f.on || !length(f.macs) || core.small()) return;
	let H = require('doorman.history'), all = H.days_of(f.macs, DAYS + 1), told = core.read_json(FILE, {}), day = H.day_key(core.now()), names = null;
	for (let mac, days in all) {
		let j = judge(days);
		if (!j.odd || told[mac] == day) continue;
		if (!names) { names = {}; for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname || ''; }
		// Blocked already: it can't upload any more.
		told[mac] = day;
		core.ensure_dir(core.RUN);
		core.write_json(FILE, told);
		core.event('odd_upload', { mac, name: names[mac] ?? '', used: j.today, usual: j.usual });
	}
}

function status() {
	let f = conf(core.cursor()), out = {}, can = !core.small() && !!fs.stat('/usr/sbin/nlbw');
	if (can && length(f.macs)) for (let mac, days in require('doorman.history').days_of(f.macs, DAYS + 1)) {
		let j = judge(days);
		out[mac] = { days: j.known, usual: j.usual, today: j.today, odd: j.odd };
	}
	return { can, small: core.small(), on: f.on, macs: f.macs, need: NEED, devices: out };
}

// f: { on, macs }, both optional.
function set(f) {
	let c = core.cursor();
	c.set('doorman', 'odd', 'odd');
	if ('macs' in f) {
		if (type(f.macs) != 'array' || length(f.macs) > MOST) return { error: 'pick up to 64 devices' };
		let l = filter(map(f.macs, (m) => require('doorman.devices').norm_mac(m)), (m) => m);
		if (length(l)) c.set('doorman', 'odd', 'mac', l); else c.delete('doorman', 'odd', 'mac');
	}
	if ('on' in f) c.set('doorman', 'odd', 'on', f.on ? '1' : '0');
	c.commit('doorman');
	if (f.on) require('doorman.push').want('odd');
	next = 0;
	return { ok: true };
}

return { tick, status, set, judge };
