// Doorman smart plugs and lights: Tasmota, Shelly and WLED, asked straight on
// the home network. No account and no cloud, so it works without internet too.
//
// They are found by asking each device at home one harmless question per kind.
// Only devices without a password of their own can be used.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = '/etc/doorman/smart.json';
const MAX = 40, MAX_RULES = 60, LATE = 300;       // seconds a set time may be caught up on

function private_ip(ip) { return !!match(ip ?? '', /^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9.]+$/s); }
function load() { let j = core.read_json(FILE, null); return type(j) == 'object' ? { devices: j.devices ?? {}, rules: j.rules ?? [], timers: j.timers ?? {} } : { devices: {}, rules: [], timers: {} }; }
function save(s) { core.ensure_dir('/etc/doorman'); core.write_json(FILE, s); }
function clean(x) { x = trim(replace('' + (x ?? ''), /[[:cntrl:]]+/gs, ' ')); return length(x) > 60 ? substr(x, 0, 60) : x; }
function obj(x) { return type(x) == 'object' ? x : {}; }
function pct(x) { return x == null ? null : min(max(int(+x), 0), 100); }

// Every known device with its address now.
function where() {
	let out = {};
	for (let d in require('doorman.devices').list()) if (private_ip(d.ip)) out[d.mac] = d;
	return out;
}

// --- what each kind says ---

// { kind, gen, name, locked } from the answers to the three questions, or null.
function which(shelly, tasmota, wled) {
	if (type(shelly) == 'object' && +(shelly.gen ?? 0) >= 2) return { kind: 'shelly', gen: 2, name: clean(shelly.name), locked: !!shelly.auth_en };
	if (type(shelly) == 'object' && type(shelly.type) == 'string' && shelly.mac) return { kind: 'shelly', gen: 1, name: '', locked: !!shelly.auth };
	if (type(tasmota) == 'object') {
		if (type(tasmota.Status) == 'object') { let f = tasmota.Status.FriendlyName; return { kind: 'tasmota', gen: 1, name: clean(tasmota.Status.DeviceName || (type(f) == 'array' ? f[0] : f)), locked: false }; }
		if (index(tasmota.WARNING ?? '', 'user=') >= 0) return { kind: 'tasmota', gen: 1, name: '', locked: true };
	}
	if (type(wled) == 'object' && (wled.brand == 'WLED' || (wled.leds && wled.ver))) return { kind: 'wled', gen: 1, name: clean(wled.name), locked: false };
	return null;
}

function ask_url(ip, s) {
	return 'http://' + ip + (s.kind == 'tasmota' ? '/cm?cmnd=Status%200' : s.kind == 'wled' ? '/json/state' : s.gen == 2 ? '/rpc/Shelly.GetStatus' : '/status');
}

// What can be switched: [{ id, type, on, level, watts }].
function parts(s, a) {
	let out = [];
	if (type(a) != 'object') return out;
	if (s.kind == 'wled') { if ('on' in a) push(out, { id: 'l0', type: 'light', on: !!a.on, level: pct(+(a.bri ?? 0) * 100 / 255), watts: null }); }
	else if (s.kind == 'tasmota') {
		let t = obj(a.StatusSTS), w = obj(obj(a.StatusSNS).ENERGY).Power, dim = 'Dimmer' in t;
		for (let i = 0; i <= 8; i++) {
			let v = t[i ? 'POWER' + i : 'POWER'];
			if (v != null) push(out, { id: (dim && !length(out) ? 'l' : 's') + max(i, 1), type: dim && !length(out) ? 'light' : 'switch', on: v == 'ON', level: dim && !length(out) ? pct(t.Dimmer) : null, watts: null });
		}
		if (length(out) && type(w) in ['int', 'double']) out[0].watts = +w;
	} else if (s.gen == 2) {
		for (let k in sort(keys(a))) {
			let m = match(k, /^(switch|light):([0-9])$/s);
			if (m && type(a[k]) == 'object') push(out, { id: substr(m[1], 0, 1) + m[2], type: m[1], on: !!a[k].output, level: m[1] == 'light' ? pct(a[k].brightness) : null, watts: a[k].apower ?? null });
		}
	} else {
		let l = type(a.lights) == 'array' ? a.lights : [], r = type(a.relays) == 'array' ? a.relays : [], w = type(a.meters) == 'array' ? a.meters : [];
		for (let i = 0; i < length(l); i++) push(out, { id: 'l' + i, type: 'light', on: !!l[i].ison, level: pct(l[i].brightness), watts: w[i]?.power ?? null });
		for (let i = 0; i < length(r); i++) push(out, { id: 's' + i, type: 'switch', on: !!r[i].ison, level: null, watts: length(l) ? null : (w[i]?.power ?? null) });
	}
	return out;
}

// The address that does it. level: 1 to 100, or null.
function do_url(ip, s, part, on, level) {
	let light = substr(part, 0, 1) == 'l', n = substr(part, 1), base = 'http://' + ip;
	if (s.kind == 'wled') return base + '/win&T=' + (on ? 1 : 0) + (on && level ? '&A=' + int(level * 255 / 100) : '');
	if (s.kind == 'tasmota') return base + '/cm?cmnd=' + (on && level ? 'Dimmer%20' + level : 'Power' + n + '%20' + (on ? 'ON' : 'OFF'));
	if (s.gen == 2) return base + sprintf('/rpc/%s.Set?id=%s&on=%s', light ? 'Light' : 'Switch', n, on ? 'true' : 'false') + (light && on && level ? '&brightness=' + level : '');
	return base + sprintf('/%s/%s?turn=%s', light ? 'light' : 'relay', n, on ? 'on' : 'off') + (light && on && level ? '&brightness=' + level : '');
}

// --- find and use ---

function find() {
	let s = load(), at = where(), urls = {}, tried = 0, fresh = 0, locked = [], ips = [];
	for (let mac, d in at) if (d.online && d.state != 'blocked' && length(ips) < 120) push(ips, d.ip);
	let open = length(ips) ? require('doorman.ports').probe(ips, [80]) : {};
	for (let mac, d in at) {
		if (!d.online || !open[d.ip]) continue;
		tried++;
		urls[mac + ' s'] = 'http://' + d.ip + '/shelly';
		urls[mac + ' t'] = 'http://' + d.ip + '/cm?cmnd=Status%200';
		urls[mac + ' w'] = 'http://' + d.ip + '/json/info';
	}
	let got = core.fetch_all(urls, 4), read = (k) => core.parse_json(got[k] ?? '', null);
	for (let mac, d in at) {
		let w = which(read(mac + ' s'), read(mac + ' t'), read(mac + ' w'));
		if (!w) continue;
		if (w.locked) { push(locked, d.name || d.hostname || w.name || mac); continue; }
		if (!s.devices[mac]) { if (length(s.devices) >= MAX) break; fresh++; }
		s.devices[mac] = { kind: w.kind, gen: w.gen, name: w.name };
	}
	save(s);
	return { ok: true, asked: length(ips), new: fresh, found: length(s.devices), locked };
}

function status() {
	let s = load(), at = length(s.devices) ? where() : {}, urls = {}, out = [];
	for (let mac, d in s.devices) if (at[mac]?.online) urls[mac] = ask_url(at[mac].ip, d);
	let got = core.fetch_all(urls, 3);
	for (let mac, d in s.devices) {
		let p = parts(d, core.parse_json(got[mac] ?? '', null));
		push(out, { mac, name: at[mac]?.name || d.name || at[mac]?.hostname || mac, kind: d.kind, online: length(p) > 0,
			parts: map(p, (x) => ({ ...x, timer: s.timers[mac + ' ' + x.id] ?? null })) });
	}
	return { devices: sort(out, (a, b) => lc(a.name) < lc(b.name) ? -1 : 1), rules: s.rules, now: core.now() };
}

function known(s, mac, part) { return s.devices[mac] && match('' + (part ?? ''), /^[sl][0-9]$/s) ? null : { error: 'unknown plug or light' }; }

function turn(mac, part, on, level) {
	let s = load(); mac = lc('' + (mac ?? ''));
	let e = known(s, mac, part);
	if (e) return e;
	if (level != null && (!match('' + level, /^[0-9]{1,3}$/s) || +level < 1 || +level > 100)) return { error: 'the brightness must be 1 to 100' };
	let d = where()[mac];
	if (!d?.online) return { error: 'it is not on your network now' };
	let r = core.fetch_all({ a: do_url(d.ip, s.devices[mac], part, !!on, level == null ? null : +level) }, 4);
	if (r.a == null) return { error: 'it did not answer' };
	// A timer that wanted just this has nothing left to do.
	let f = load(), k = mac + ' ' + part;
	if (f.timers[k] && f.timers[k].on == !!on) { delete f.timers[k]; save(f); }
	return { ok: true, name: d.name || s.devices[mac].name || d.hostname || mac };
}

// Turn it off (or on) once, some minutes from now; 0 minutes ends the timer.
function timer(b) {
	let s = load(), mac = lc('' + (b.mac ?? '')), e = known(s, mac, b.part), k = mac + ' ' + b.part;
	if (e) return e;
	if (!match('' + (b.minutes ?? ''), /^[0-9]{1,4}$/s) || +b.minutes > 1440) return { error: 'choose 1 to 1440 minutes' };
	if (+b.minutes) s.timers[k] = { on: !!b.on, until: core.now() + b.minutes * 60 };
	else delete s.timers[k];
	save(s);
	return { ok: true };
}

// A set time, on chosen days (0 is Sunday); none means every day.
function rule_add(b) {
	let s = load(), mac = lc('' + (b.mac ?? '')), e = known(s, mac, b.part);
	if (e) return e;
	if (!match('' + (b.time ?? ''), /^([01][0-9]|2[0-3]):[0-5][0-9]$/s)) return { error: 'the time must look like 18:30' };
	let days = b.days ?? [];
	if (type(days) != 'array' || length(filter(days, (d) => !(d in [0, 1, 2, 3, 4, 5, 6])))) return { error: 'bad days' };
	if (length(s.rules) >= MAX_RULES) return { error: 'that is the most there can be' };
	let id = 1;
	for (let r in s.rules) id = max(id, r.id + 1);
	push(s.rules, { id, mac, part: b.part, on: !!b.on, time: b.time, days: sort(uniq(days)) });
	save(s);
	return { ok: true, id };
}

function rule_del(id) {
	let s = load(), left = filter(s.rules, (r) => r.id != +id);
	if (length(left) == length(s.rules)) return { error: 'no such time' };
	s.rules = left; save(s);
	return { ok: true };
}

function forget(mac) {
	let s = load(); mac = lc('' + (mac ?? ''));
	if (!s.devices[mac]) return { error: 'unknown plug or light' };
	delete s.devices[mac];
	s.rules = filter(s.rules, (r) => r.mac != mac);
	for (let k in keys(s.timers)) if (index(k, mac + ' ') == 0) delete s.timers[k];
	save(s);
	return { ok: true };
}

// Which set times are due: now, or missed by a few minutes.
function due(rules, now) {
	let t = localtime(now), at = t.hour * 60 + t.min;
	return filter(rules, (r) => {
		let late = at - (+substr(r.time, 0, 2) * 60 + +substr(r.time, 3));
		return late >= 0 && late * 60 < LATE && (!length(r.days) || (t.wday % 7) in r.days);
	});
}

let done = {};            // rule -> the day it ran, only in the watcher
function tick() {
	if (!fs.stat(FILE)) return;
	let s = load(), now = core.now(), t = localtime(now), day = t.year * 1000 + t.yday, changed = false;
	if (t.year < 2024) return;          // the clock isn't set yet
	for (let k, x in s.timers) {
		if (x.until > now) continue;
		let f = split(k, ' ');
		// Off by itself matters: try for a while when it doesn't answer.
		if (!turn(f[0], f[1], x.on)?.error || now - x.until > LATE) { delete s.timers[k]; changed = true; }
	}
	for (let r in due(s.rules, now)) if (done[r.id] != day && !turn(r.mac, r.part, r.on)?.error) done[r.id] = day;
	if (!changed) return;
	// Someone may have set another timer meanwhile.
	let f = load();
	for (let k, x in f.timers) if (!s.timers[k] && x.until <= now) delete f.timers[k];
	save(f);
}

return { which, parts, do_url, due, find, status, turn, timer, rule_add, rule_del, forget, tick };
