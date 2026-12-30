// A quieter WiFi channel by itself: once a night the router listens to the
// WiFi around it three times, and moves only when another channel is clearly
// better every time. Moving cuts the WiFi for a few seconds, so it happens at
// 4 o'clock, one radio at a time, and is taken back when the WiFi or the
// devices on it don't come back.
'use strict';

let core = require('doorman.core');

const FILE = '/etc/doorman/night.json';
const HOUR = 4, KEEP = 20;
const TIMES = 3, BETWEEN = 20;       // how often it listens, and the seconds in between
const FACTOR = 0.5, LESS = 1.0;      // half the noise at most, and a difference that can be felt

function on(c) { return c.get('doorman', 'main', 'night_channel') == '1'; }

// Why this radio has to stay where it is, or null.
function fixed(c, radio) {
	if (require('doorman.mesh').uses_radio(c, radio)) return 'mesh';
	if (c.get('wireless', radio, 'dm_channel')) return 'uplink';
	let why = null;
	c.foreach('wireless', 'wifi-iface', (s) => { if (s.device == radio && s.disabled != '1' && (s.mode ?? 'ap') != 'ap') why = 'link'; });
	return why;
}

// The channel to move to, or null. seen: the same radio from every scan.
function pick(seen) {
	let sum = {}, cur = seen[0]?.current;
	if (!cur || length(seen) < TIMES) return null;
	for (let s in seen) {
		if (s.current != cur) return null;
		for (let c in s.channels ?? []) { let x = sum[c.channel] ??= { score: 0.0, times: 0 }; x.score += c.score; x.times++; }
	}
	let now = sum[cur], best = null;
	if (!now || now.times < length(seen)) return null;
	for (let ch, x in sum) if (x.times == length(seen) && (!best || x.score < best.score)) best = { channel: +ch, score: x.score };
	if (!best || best.channel == cur) return null;
	// Better on average, and never worse in any of them.
	for (let s in seen) {
		let of = {};
		for (let c in s.channels) of[c.channel] = c.score;
		if (of[best.channel] >= of[cur]) return null;
	}
	let n = length(seen);
	return best.score <= now.score * FACTOR && (now.score - best.score) / n >= LESS ? best.channel : null;
}

function connected() { return length(require('doorman.wifidoc').clients().clients); }

function note(entry) {
	let st = core.read_json(FILE, {});
	st.moves = slice([...(st.moves ?? []), entry], -KEEP);
	core.ensure_dir('/etc/doorman');
	core.write_json(FILE, st);
}

// Moves one radio. Returns true when it stayed there.
function move(radio, from, to) {
	let wifi = require('doorman.wifi'), before = connected();
	let r = wifi.set_radio(radio.radio, { channel: to });
	if (r.error) return null;
	let mine = core.pending_id(), ok = wifi.wait_radios_up(40);
	// Somebody was connected: at least one device has to find it again.
	for (let i = 0; ok && before > 0 && i < 9; i++) { if (connected() > 0) break; system('sleep 4'); if (i == 8) ok = connected() > 0; }
	if (core.pending_id() != mine) ok = false;           // the router took it back already
	else if (ok) core.confirm();
	else core.revert(true);
	note({ time: core.now(), band: radio.band, from, to, ok });
	core.event(ok ? 'channel_moved' : 'channel_back', { band: radio.band, from, to });
	return ok;
}

// The whole night's work, in a process of its own.
function run() {
	let doc = require('doorman.wifidoc'), seen = {}, moved = 0;
	if (core.pending_change()) return { error: 'another change is waiting for confirmation' };
	for (let i = 0; i < TIMES; i++) {
		if (i) system('sleep ' + BETWEEN);
		for (let r in doc.scan().radios) push(seen[r.radio] ??= [], r);
	}
	for (let id, l in seen) {
		let to = fixed(core.cursor(), id) ? null : pick(l);
		if (to && move(l[0], l[0].current, to)) moved++;
	}
	return { ok: true, moved };
}

// Called by the watcher every loop.
let next = 0;
function tick() {
	let now = core.now();
	if (now < next && next - now < 120) return;
	next = now + 60;
	if (localtime(now).hour != HOUR || !on(core.cursor())) return;
	let st = core.read_json(FILE, {}), day = require('doorman.history').day_key(now);
	if (st.day == day) return;
	core.ensure_dir('/etc/doorman');
	core.write_json(FILE, { ...st, day, looked: now });
	system('/usr/bin/doorman channel-night >/dev/null 2>&1 </dev/null &');
}

function status() {
	let c = core.cursor(), st = core.read_json(FILE, {}), stay = [];
	c.foreach('wireless', 'wifi-device', (s) => { let w = s.disabled == '1' ? null : fixed(c, s['.name']); if (w) push(stay, { radio: s['.name'], band: s.band ?? null, why: w }); });
	return { on: on(c), hour: HOUR, looked: st.looked ?? 0, moves: reverse([...(st.moves ?? [])]), stay };
}

function set(v) {
	let c = core.cursor();
	c.set('doorman', 'main', 'night_channel', v ? '1' : '0');
	c.commit('doorman');
	return { ok: true };
}

return { tick, run, status, set, pick, fixed };
