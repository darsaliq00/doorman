// A second router that hands out addresses (somebody plugged one in the wrong
// way round): some devices then get an address that leads nowhere, and have no
// internet. Doorman asks the home network for an address now and then, like
// any device that joins. This router doesn't hear its own question, so every
// answer comes from somewhere else. Nothing is taken: only the offer is read.
//
// Needs the small package ucode-mod-socket (extras.sh installs it).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/dhcpwatch.json';
const EVERY = 900, AGAIN = 86400;

function have() { return fs.stat('/usr/lib/ucode/socket.so') != null; }

function as_list(x) { return type(x) == 'array' ? x : x ? [x] : []; }

function on(c) { return c.get('doorman', 'main', 'dhcp_watch') != '0'; }

// Only a router that gives out the addresses itself can call another one wrong.
function ours(c) { return !require('doorman.mode').behind() && c.get('dhcp', 'lan') == 'dhcp' && c.get('dhcp', 'lan', 'ignore') != '1'; }

// --- The question and the answer ---

function bytes_of(mac) { return map(split(mac, ':'), (x) => hex(x)); }
function text(list) { return join('', map(list, (b) => chr(b & 255))); }
function mac_at(s, i) { return join(':', map([0, 1, 2, 3, 4, 5], (n) => sprintf('%02x', ord(s, i + n)))); }
function ip_at(s, i) { return join('.', map([0, 1, 2, 3], (n) => ord(s, i + n))); }
function word(s, i) { return ord(s, i) * 256 + ord(s, i + 1); }

function sum16(list) {
	let n = 0;
	for (let i = 0; i < length(list); i += 2) n += list[i] * 256 + (list[i + 1] ?? 0);
	while (n > 0xffff) n = (n & 0xffff) + (n >> 16);
	return ~n & 0xffff;
}

// A whole DHCPDISCOVER frame. The card's own address sends it, so that no
// switch learns a new one; inside, a made-up one asks, always the same.
function discover(own, xid) {
	let me = bytes_of(own), ask = [...me];
	ask[0] = (ask[0] | 2) ^ 0x40;
	let zeros = (n) => { let l = []; for (let i = 0; i < n; i++) push(l, 0); return l; };
	let dhcp = [1, 1, 6, 0, (xid >> 24) & 255, (xid >> 16) & 255, (xid >> 8) & 255, xid & 255, 0, 0, 0x80, 0, ...zeros(16), ...ask, ...zeros(10 + 192),
		99, 130, 83, 99, 53, 1, 1, 55, 3, 1, 3, 6, 255];
	while (length(dhcp) < 300) push(dhcp, 0);
	let ulen = length(dhcp) + 8, total = ulen + 20;
	let ip = [0x45, 0, total >> 8, total & 255, 0, 0, 0, 0, 64, 17, 0, 0, 0, 0, 0, 0, 255, 255, 255, 255], sum = sum16(ip);
	ip[10] = sum >> 8; ip[11] = sum & 255;
	return text([255, 255, 255, 255, 255, 255, ...me, 8, 0, ...ip, 0, 68, 0, 67, ulen >> 8, ulen & 255, 0, 0, ...dhcp]);
}

// The offer in a frame that answers us, or null: { mac, ip, router }.
function offer(f, xid) {
	if (length(f) < 14 + 20 + 8 + 240 || word(f, 12) != 0x0800 || ord(f, 23) != 17) return null;
	let u = 14 + (ord(f, 14) & 15) * 4, d = u + 8;
	if (length(f) < d + 240 || word(f, u) != 67 || ord(f, d) != 2) return null;
	if (word(f, d + 4) != ((xid >> 16) & 0xffff) || word(f, d + 6) != (xid & 0xffff)) return null;
	let r = { mac: mac_at(f, 6), ip: ip_at(f, 26), router: null }, kind = 0;
	for (let i = d + 240; i + 1 < length(f);) {
		let o = ord(f, i);
		if (o == 255) break;
		if (o == 0) { i++; continue; }
		let n = ord(f, i + 1);
		if (i + 2 + n > length(f)) break;
		if (o == 53 && n == 1) kind = ord(f, i + 2);
		else if (o == 54 && n == 4) r.ip = ip_at(f, i + 2);
		else if (o == 3 && n >= 4) r.router = ip_at(f, i + 2);
		i += 2 + n;
	}
	return kind == 2 ? r : null;
}

// Asks on one network card and waits. Returns a list of offers, or { error }.
function probe(card, ms) {
	if (!have()) return { error: 'needs the package ucode-mod-socket' };
	let own = lc(trim(fs.readfile('/sys/class/net/' + card + '/address') ?? ''));
	if (!match(own, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s)) return { error: 'no such network' };
	let S = require('socket');
	if (S.AF_PACKET == null) return { error: 'this OpenWrt is too old for it' };
	// Every kind of frame, or none that this router sends itself.
	let s = S.create(S.AF_PACKET, S.SOCK_RAW | S.SOCK_NONBLOCK, 0x0008);
	if (!s) return { error: 'could not listen: ' + S.error() };
	let where = { family: S.AF_PACKET, protocol: 0x0800, interface: card, address: 'ff:ff:ff:ff:ff:ff' };
	let got = {}, xid = 0x44000000 + (core.now() & 0xffffff);
	if (!s.bind(where)) { let e = s.error(); s.close(); return { error: 'could not listen: ' + e }; }
	let q = discover(own, xid), start = int(core.mono() * 1000), left = ms, asked = 0;
	while (left > 0) {
		if (asked == 0 || (asked == 1 && left < ms / 2)) { s.send(q, 0, where); asked++; }
		let ready = S.poll(min(left, 300), [s, S.POLLIN]);
		for (let n = 0; n < 200 && length(ready ?? []); n++) {
			let f = s.recv(1600);
			if (!length(f ?? '')) break;
			let o = offer(f, xid);
			if (o && o.mac != own) got[o.mac] = o;
		}
		left = ms - (int(core.mono() * 1000) - start);
	}
	s.close();
	return values(got);
}

// --- Looking, and telling ---

function port_of(mac) {
	let j = require('doorman.jacks').status(true);
	for (let p in j.ports) if (mac in (p.devices ?? [])) return p.title;
	return null;
}

// Run by the watcher in the background, and by the app.
function look() {
	let c = core.cursor(), was = core.read_json(FILE, {}), now = core.now();
	let r = probe(core.settings().lan, 3000);
	core.ensure_dir(core.RUN);
	if (type(r) != 'array') { core.write_json(FILE, { ...was, time: now, error: r.error, found: [] }); return { error: r.error }; }
	let fine = as_list(c.get('doorman', 'main', 'dhcp_ok')), names = {}, told = was.told ?? {}, found = [];
	for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname || '';
	for (let o in r) {
		let port = null;
		try { port = port_of(o.mac); } catch (e) {}
		push(found, { ...o, name: names[o.mac] ?? '', port, ok: o.mac in fine });
	}
	for (let o in found) {
		if (o.ok || (now - (told[o.mac] ?? 0) < AGAIN && now >= told[o.mac])) continue;
		told[o.mac] = now;
		core.event('second_dhcp', { mac: o.mac, name: o.name, ip: o.ip, port: o.port });
	}
	for (let m, t in told) if (now - t > AGAIN) delete told[m];
	core.write_json(FILE, { time: now, found, told });
	return { ok: true, found };
}

// Called by the watcher every loop.
let next = 0;
function tick() {
	let now = core.mono();
	if (now < next) return;
	next = now + EVERY;
	let c = core.cursor();
	if (have() && on(c) && ours(c)) system('/usr/bin/doorman dhcp-look >/dev/null 2>&1 </dev/null &');
}

function status() {
	let c = core.cursor(), st = core.read_json(FILE, {}), fine = as_list(c.get('doorman', 'main', 'dhcp_ok'));
	return { can: have() && ours(c), why: !ours(c) ? 'behind' : !have() ? 'package' : null, on: on(c), time: st.time ?? 0, error: st.error ?? null,
		found: map(st.found ?? [], (o) => ({ ...o, ok: o.mac in fine })) };
}

// f: { on } or { mac, ok }: a second one that is meant to be there.
function set(f) {
	let c = core.cursor();
	if ('on' in f) c.set('doorman', 'main', 'dhcp_watch', f.on ? '1' : '0');
	if ('mac' in f) {
		let mac = require('doorman.devices').norm_mac(f.mac);
		if (!mac) return { error: 'bad mac' };
		let l = filter(as_list(c.get('doorman', 'main', 'dhcp_ok')), (m) => m != mac);
		if (f.ok) push(l, mac);
		if (length(l)) c.set('doorman', 'main', 'dhcp_ok', l); else c.delete('doorman', 'main', 'dhcp_ok');
	}
	c.commit('doorman');
	if (f.on) next = 0;
	return { ok: true };
}

return { tick, look, status, set, probe, discover, offer };
