// The room radar: in which room is a phone, and who is that stranger on the
// WiFi? A router can't see where a phone stands. It hears how loud each of its
// antennas gets it, and some phones also tell which networks they hear
// themselves (802.11k). The owner walks through every room once with a phone,
// and later each device is compared with what was heard there: a room, never a
// spot, and sometimes the wrong one.
//
// Nothing runs on its own: only while the page is open. Where somebody was is
// not kept, only the last look, in RAM.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const KEEP = '/etc/doorman/rooms.json';         // what every room sounds like
const LAST = core.RUN + '/rooms-last.json';     // the last look
const WALK = core.RUN + '/rooms-walk.json';     // the phone that is teaching or searching
const HEARD = core.RUN + '/rooms-heard.json';   // what the phones hear themselves
const ASKED = core.RUN + '/rooms-asked';
const MOST = 30, ENOUGH = 8, TIME = 60, NEW = 7 * 86400;
const OTHER_BAND = 8;                           // 5 GHz arrives about this much weaker

// The maths module isn't on every router.
function abs(x) { return x < 0 ? -x : x; }
function root(x) {
	if (x <= 0) return 0.0;
	let r = x > 1 ? x * 1.0 : 1.0;
	for (let i = 0; i < 30; i++) r = (r + x / r) / 2;
	return r;
}
// e to the power of -x, for x from 0 up.
function fade(x) {
	if (x > 60) return 0.0;
	let y = x / 64.0, r = 1 / (1 + y + y * y / 2 + y * y * y / 6);
	for (let i = 0; i < 6; i++) r *= r;
	return r;
}

// "iw dev X station dump": how each antenna hears each station.
function parse(txt, ap) {
	let out = [], cur = null;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^Station ([0-9a-f:]{17})/);
		if (m) { push(out, cur = { mac: m[1], band: ap.band, ifname: ap.ifname, signal: null, ants: [], idle: null }); continue; }
		if (!cur) continue;
		if ((m = match(line, /^\s*signal:\s*(-?[0-9]+)\s*(\[([^\]]*)\])?/))) {
			cur.signal = +m[1];
			cur.ants = map(filter(split(m[3] ?? '', ','), (x) => length(trim(x))), (x) => +trim(x));
		}
		else if ((m = match(line, /^\s*inactive time:\s*([0-9]+)/))) cur.idle = int(+m[1] / 1000);
	}
	return filter(out, (x) => x.signal != null && x.signal < 0);
}

function hear() {
	let out = {};
	for (let ifname, ap in require('doorman.wifidoc').aps())
		if (ap.band) for (let x in parse(core.sh('iw dev ' + core.shq(ifname) + ' station dump 2>/dev/null'), ap)) out[x.mac] = x;
	return out;
}

// --- What the phones hear themselves ---

// Lines of "ubus subscribe hostapd.X": phone -> { network: dBm }.
function parse_reports(txt) {
	let out = {};
	for (let line in split(txt ?? '', '\n')) {
		let r = index(line, 'beacon-report') < 0 ? null : core.parse_json(line, null)?.['beacon-report'];
		if (type(r) != 'object' || !r.address || !r.bssid || !(r.rcpi > 0 && r.rcpi <= 220)) continue;
		(out[lc(r.address)] ??= {})[lc(r.bssid)] = int(r.rcpi / 2) - 110;
	}
	return out;
}

function reports() {
	let h = core.read_json(HEARD, {}), txt = fs.readfile(ASKED), now = core.now();
	if (txt != null) {
		fs.unlink(ASKED);
		for (let mac, nets in parse_reports(txt)) h[mac] = { t: now, nets };
		for (let mac in keys(h)) if (now - h[mac].t > TIME || h[mac].t > now) delete h[mac];
		core.write_json(HEARD, h);
	}
	return h;
}

// Asks these phones which networks they hear on 2.4 GHz, in the background.
// Only the ones that said they can answer, and not again within [every] seconds.
function ask(list, every) {
	let st = fs.stat(ASKED + '.new'), now = core.now(), h = core.read_json(HEARD, {}), aps = {}, can = {}, calls = '';
	if (st && now - st.mtime < 10) return 0;
	for (let x in list) aps[x.ifname] = true;
	for (let i in keys(aps)) {
		let r = core.parse_json(core.sh('ubus call hostapd.' + core.shq(i) + ' get_clients 2>/dev/null'), {});
		for (let mac, c in r?.clients ?? {}) if (type(c.rrm) == 'array' && (c.rrm[0] & 0x20)) can[mac] = true;
	}
	let n = 0;
	for (let x in list) {
		if (!can[x.mac] || (h[x.mac] && now - h[x.mac].t < every)) continue;
		n++;
		calls += sprintf('ubus call hostapd.%s rrm_beacon_req %s; ', core.shq(x.ifname),
			core.shq(sprintf('%J', { addr: x.mac, mode: 1, op_class: 81, channel: 0, duration: 50, bssid: 'ff:ff:ff:ff:ff:ff' })));
	}
	if (!n) return 0;
	core.ensure_dir(core.RUN);
	let f = core.shq(ASKED + '.new');
	system(sprintf('(ubus subscribe %s > %s & p=$!; sleep 1; %ssleep 3; kill $p; mv %s %s) >/dev/null 2>&1 &',
		join(' ', map(keys(aps), (i) => core.shq('hostapd.' + i))), f, calls, f, core.shq(ASKED)));
	return n;
}

// --- Comparing ---

// One look as numbers: the signal, each antenna next to it, and the networks heard.
function numbers(x, nets) {
	let out = { ['b:' + x.band]: x.signal };
	for (let i, a in x.ants) if (a < 0 && a > -110) out[sprintf('a:%s:%d', x.band, i)] = a - x.signal;
	for (let b, dbm in nets ?? {}) out['n:' + b] = dbm;
	return out;
}

function middle(list) {
	let m = 0.0, s = 0.0;
	for (let v in list) m += v;
	m /= length(list);
	for (let v in list) s += (v - m) * (v - m);
	return [m, root(s / length(list))];
}

// Many looks from walking around in one room: middle and spread of every number.
function learn(looks) {
	let all = {}, out = {};
	for (let l in looks) for (let k, v in l) push(all[k] ??= [], v);
	for (let k, v in all) if (length(v) >= (substr(k, 0, 1) == 'n' ? 1 : 5)) {
		let m = middle(v);
		out[k] = [int(m[0] * 10) / 10.0, int(m[1] * 10) / 10.0];
	}
	return out;
}

function level(room, band) {
	let own = room['b:' + band];
	if (own) return { m: own[0], s: own[1], same: true };
	let o = room[band == '5g' ? 'b:2g' : 'b:5g'];
	return o ? { m: o[0] + (band == '5g' ? -OTHER_BAND : OTHER_BAND), s: o[1], same: false } : null;
}

function band_of(look) { return 'b:5g' in look ? '5g' : 'b:2g' in look ? '2g' : null; }
function off(d, s) { let z = d / s; return min(z * z, 9.0); }

// How far a look is from a room (0: just like it), and how many networks both know.
function far(look, room, mine) {
	let band = band_of(look), l = band ? level(room, band) : null;
	if (!l) return null;
	let sum = 3 * off(look['b:' + band] - l.m, max(l.s, 4) + (mine ? 0 : 2) + (l.same ? 0 : 3)), w = 3.0, nets = 0;
	for (let k, v in look) {
		let r = room[k];
		if (!r) continue;
		if (substr(k, 0, 1) == 'a') { sum += 0.3 * off(v - r[0], max(r[1], 4)); w += 0.3; }
		else if (substr(k, 0, 1) == 'n') { sum += off(v - r[0], max(r[1], 5)); w += 1; nets++; }
	}
	return { cost: sum / w, nets };
}

// The rooms a look fits, the likeliest first: [{ name, p }]; null is outside
// or far away: weaker than in every room that was taught.
function place(look, rooms, mine) {
	let band = band_of(look), list = [], weakest = null, nets = 0;
	if (!band) return [];
	for (let r in rooms) {
		let f = far(look, r.sounds, mine);
		if (!f) continue;
		push(list, { name: r.name, cost: f.cost });
		nets = max(nets, f.nets);
		let l = level(r.sounds, band).m;
		if (weakest == null || l < weakest) weakest = l;
	}
	if (!length(list)) return [];
	let best = 9.0;
	for (let l in list) best = min(best, l.cost);
	let under = weakest - look['b:' + band];
	push(list, { name: null, cost: (3 * (under >= 12 ? 0.0 : off(12 - under, 6)) + 2 * nets) / (3 + nets) });
	// Like no room, and not weak either: better no answer than a wrong one.
	if (best > 6 && list[-1].cost > 2) return [];
	let sure = 2.0 + 0.35 * min(nets, 8), all = 0.0;
	for (let l in list) all += (l.p = fade(l.cost * sure / 2));
	return sort(map(list, (l) => ({ name: l.name, p: l.p / all })), (a, b) => b.p - a.p);
}

// Half of the last look and half of this one, so one odd reading moves nobody.
function smooth(now, before) {
	if (!length(now) || !length(before ?? [])) return now;
	let old = {};
	for (let b in before) old[b.name ?? ''] = b.p;
	return sort(map(now, (n) => ({ name: n.name, p: (n.p + (old[n.name ?? ''] ?? 0)) / 2 })), (a, b) => b.p - a.p);
}

// --- Rooms ---

function rooms() {
	let l = core.read_json(KEEP, null)?.rooms;
	return type(l) == 'array' ? l : [];
}

function save(list) { core.ensure_dir('/etc/doorman'); core.write_json(KEEP, { rooms: list }); fs.chmod(KEEP, 0600); }

// Which other rooms sound so alike that they can be mixed up?
function mixed(r, all) {
	let look = {};
	for (let k, v in r.sounds) if (k != 'b:2g' || !r.sounds['b:5g']) look[k] = v[0];
	return map(filter(place(look, all, true), (p) => p.name != null && p.name != r.name && p.p >= 0.2), (p) => p.name);
}

// The phone that walks around: how the router hears it, once a second.
function sample(mac, fresh) {
	let w = core.read_json(WALK, null), now = core.now();
	if (fresh || w?.mac != mac) w = { mac, looks: [], nets: [] };
	let x = mac ? hear()[mac] : null, h = reports()[mac];
	if (x) push(w.looks, { t: now, ...x });
	if (h && w.nets[-1]?.t != h.t) push(w.nets, h);
	w.looks = slice(w.looks, -90); w.nets = slice(w.nets, -12);
	core.ensure_dir(core.RUN);
	core.write_json(WALK, w);
	if (x) ask([x], 5);
	return x ? { signal: x.signal, band: x.band } : null;
}

function teach(b) {
	let name = trim(replace('' + (b.name ?? ''), /[^[:print:]\x80-\xff]/g, '')), now = core.now(), w = core.read_json(WALK, null);
	if (!length(name) || length(name) > 60) return { error: 'give the room a name' };
	let recent = (x) => x.t <= now && now - x.t <= TIME, looks = filter(w?.looks ?? [], recent);
	if (length(looks) < ENOUGH) return { error: 'the router did not hear this phone often enough. Connect it to this router\'s WiFi and try again' };
	let list = rooms(), old = filter(list, (r) => r.name == name)[0];
	if (!old && length(list) >= MOST) return { error: sprintf('%d rooms at most', MOST) };
	let sounds = learn([...map(looks, (x) => numbers(x, null)), ...map(filter(w.nets, recent), (h) => numbers({ ants: [] }, h.nets))]);
	delete sounds['b:'];
	if (!band_of(sounds)) return { error: 'the phone changed between 2.4 and 5 GHz too often. Try again' };
	// Taught on the other band before: that stays true.
	for (let k, v in old?.sounds ?? {}) {
		let g = match(k, /^[ab]:([0-9]g)/)?.[1];
		if (g && !sounds['b:' + g]) sounds[k] = v;
	}
	let dbm = +(b.signal ?? 0), r = { name, time: now, signal: dbm < 0 && dbm > -120 ? int(dbm) : null, sounds };
	save([...filter(list, (x) => x.name != name), r]);
	fs.unlink(LAST);
	return { ok: true, name, nets: length(filter(keys(sounds), (k) => substr(k, 0, 1) == 'n')), looks: length(looks) };
}

function forget(name) {
	let list = rooms(), left = filter(list, (r) => r.name != name);
	if (length(left) == length(list)) return { error: 'no such room' };
	save(left);
	fs.unlink(LAST);
	return { ok: true };
}

// Nobody gave it a name, and it either hides who it is or came lately.
function stranger(d, now) {
	return !length(d.name ?? '') && (d.state == 'pending' || !length(d.hostname ?? '') || (d.first_seen > 0 && now - d.first_seen < NEW));
}

// A sleeping phone says nothing, and the router only knows an old signal. One
// ping makes it answer.
function wake(ips) {
	let l = filter(ips, (ip) => match(ip ?? '', /^[0-9.]+$/s));
	if (length(l)) system('(for i in ' + join(' ', l) + '; do ping -c 1 -W 1 $i & done) >/dev/null 2>&1 &');
}

function status() {
	let now = core.now(), list = rooms(), heard = hear(), h = reports(), before = core.read_json(LAST, null), last = {}, out = [], known = {};
	if (!before || now - before.t > TIME || before.t > now) before = null;
	let walker = core.read_json(WALK, null)?.mac;
	for (let d in require('doorman.devices').list()) known[d.mac] = d;
	for (let mac, x in heard) {
		let d = known[mac] ?? { mac, state: 'pending' };
		let where = length(list) < 2 ? [] : smooth(place(numbers(x, h[mac]?.nets), list, mac == walker), before?.at?.[mac]);
		if (length(where)) last[mac] = where;
		let a = where[0], b = where[1];
		push(out, { mac, name: d.name || d.hostname || '', signal: x.signal, band: x.band, idle: x.idle, stranger: stranger(d, now), first_seen: d.first_seen ?? 0,
			room: a?.name ?? null, outside: !!a && a.name == null, likely: !!a && a.p >= 0.6, or: a && a.p < 0.6 && b?.name != null ? b.name : null, asks: !!h[mac] });
	}
	core.ensure_dir(core.RUN);
	core.write_json(LAST, { t: now, at: last });
	wake(map(filter(out, (x) => (x.idle ?? 0) > 5), (x) => known[x.mac]?.ip));
	if (length(list)) ask(values(heard), 20);
	return { rooms: map(list, (r) => ({ name: r.name, time: r.time, signal: r.signal ?? null, level: level(r.sounds, '2g')?.m, mixed: mixed(r, list),
		bands: filter(['2g', '5g'], (g) => r.sounds['b:' + g]) })), devices: sort(out, (a, b) => b.signal - a.signal) };
}

// How alike does the router hear two phones? 100: as if they lay side by side.
function alike(x, y, nx, ny) {
	let same = x.band == y.band, d = x.signal - y.signal;
	if (!same) d += (x.band == '5g' ? OTHER_BAND : 0) - (y.band == '5g' ? OTHER_BAND : 0);
	let sum = (d / 12.0) * (d / 12.0), a = numbers(x, nx), b = numbers(y, ny);
	for (let k in ['a', 'n']) {
		let diff = map(filter(keys(a), (i) => substr(i, 0, 1) == k && i in b), (i) => abs(a[i] - b[i]));
		if (length(diff) < 3) continue;
		let m = middle(diff)[0] / (k == 'a' ? 9.0 : 10.0);
		sum += m * m;
	}
	return int(100 * fade(sum) + 0.5);
}

function find(mac) {
	let me = core.read_json(WALK, null)?.mac, all = hear(), x = all[mac], y = me ? all[me] : null, h = reports();
	let d = filter(require('doorman.devices').list(), (i) => i.mac == mac)[0];
	wake([d?.ip]);
	ask(filter([x, y], (i) => i), 15);
	let tell = (i) => i ? { signal: i.signal, band: i.band, idle: i.idle } : null;
	return { them: tell(x), me: tell(y), self: me == mac, alike: x && y && me != mac ? alike(x, y, h[mac]?.nets, h[me]?.nets) : null, rough: x && y ? x.band != y.band : false };
}

return { status, sample, teach, forget, find, parse, parse_reports, numbers, learn, place, smooth, mixed, stranger, alike, ask, root, fade, MOST };
