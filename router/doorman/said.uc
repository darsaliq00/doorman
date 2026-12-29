// Doorman device names: what TVs, speakers, printers and smart things call
// themselves.
//
// Such devices answer two questions anyone at home may ask: mDNS ("who offers
// AirPlay, casting, printing...?") and SSDP ("which UPnP devices are here?").
// The router asks now and then, on the home network only, and keeps the
// answers in RAM. A device that never told its name otherwise gets this one.
// Nothing is sent to the internet.
//
// Sending needs the small package ucode-mod-socket (extras.sh installs it).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/said.json';
const LOCK = core.RUN + '/said.lock';
const EVERY = 3600;              // seconds between two rounds
const SOON = 300;                // ... when a device without a name came
const LISTEN = 5;                // seconds to wait for answers
const MAX = 300;                 // devices to remember
const MAX_PACKETS = 600;
const SERVICES = ['_googlecast._tcp', '_airplay._tcp', '_raop._tcp', '_androidtvremote2._tcp', '_amzn-wplay._tcp', '_sonos._tcp', '_spotify-connect._tcp',
	'_ipp._tcp', '_ipps._tcp', '_printer._tcp', '_pdl-datastream._tcp', '_hap._tcp', '_matter._tcp', '_hue._tcp', '_shelly._tcp', '_esphomelib._tcp',
	'_companion-link._tcp', '_device-info._tcp', '_smb._tcp', '_workstation._tcp', '_rtsp._tcp', '_axis-video._tcp'];

function have() { return length(filter(['/usr/lib/ucode/socket.so'], (f) => fs.stat(f))) > 0; }

// Text from another device: one line, not too long, nothing odd.
function clean(x, n) {
	x = trim(replace(replace('' + (x ?? ''), /[[:cntrl:]]+/g, ' '), /  +/g, ' '));
	return length(x) <= n ? x : trim(replace(substr(x, 0, n), /[\x80-\xff]+$/, ''));
}

// --- mDNS packets ---

function u16(s, i) { return ((ord(s, i) ?? 0) << 8) | (ord(s, i + 1) ?? 0); }

// A name at position i: [labels, position after it]. Names can point back to
// an earlier one; a broken packet must not make this run forever.
function name_at(s, i) {
	let out = [], end = null;
	for (let n = 0; n < 40; n++) {
		let l = ord(s, i);
		if (l == null) return null;
		if (l == 0) return [out, end ?? i + 1];
		if ((l & 0xc0) == 0xc0) { end ??= i + 2; i = ((l & 0x3f) << 8) | (ord(s, i + 1) ?? 0); continue; }
		if (l > 63 || i + 1 + l > length(s)) return null;
		push(out, substr(s, i + 1, l));
		i += 1 + l;
	}
	return null;
}

function text_at(s, i, len) {
	let out = {}, end = i + len;
	while (i < end) {
		let l = ord(s, i) ?? 0, kv = substr(s, i + 1, min(l, end - i - 1)), p = index(kv, '=');
		if (p > 0) out[lc(substr(kv, 0, p))] = substr(kv, p + 1);
		i += 1 + l;
	}
	return out;
}

// The services in an answer: [{ service, name, text }].
function parse_dns(s) {
	if (length(s) < 12 || !(u16(s, 2) & 0x8000)) return [];
	let i = 12, found = {}, order = [];
	let put = (labels) => {
		// "Living Room"."_airplay"."_tcp"."local"
		let n = length(labels);
		if (n < 4 || substr(labels[n - 3], 0, 1) != '_' || substr(labels[n - 4], 0, 1) == '_') return null;
		let service = lc(labels[n - 3] + '.' + labels[n - 2]), name = join('.', slice(labels, 0, n - 3)), k = service + ' ' + name;
		if (!found[k]) { found[k] = { service, name, text: {} }; push(order, k); }
		return found[k];
	};
	for (let q = u16(s, 4); q > 0; q--) { let n = name_at(s, i); if (!n) return []; i = n[1] + 4; }
	for (let r = min(u16(s, 6) + u16(s, 8) + u16(s, 10), 200); r > 0; r--) {
		let n = name_at(s, i);
		if (!n) break;
		i = n[1];
		let t = u16(s, i), len = u16(s, i + 8);
		i += 10;
		if (i + len > length(s)) break;
		if (t == 12) { let p = name_at(s, i); if (p) put(p[0]); }
		else if (t == 16) { let e = put(n[0]); if (e) e.text = { ...e.text, ...text_at(s, i, len) }; }
		else if (t == 33) put(n[0]);
		i += len;
	}
	return map(order, (k) => found[k]);
}

// A question for these services, answered to the port it came from.
function question(list) {
	let n = (x) => chr((x >> 8) & 255, x & 255), out = n(0) + n(0) + n(length(list)) + n(0) + n(0) + n(0);
	for (let x in list) {
		for (let l in split(x + '.local', '.')) out += chr(length(l)) + l;
		out += chr(0) + n(12) + n(0x8001);
	}
	return out;
}

// --- What the answers mean ---

const TV = /(^|[^a-z])tv([^a-z]|$)|chromecast|bravia|webos|roku|shield|fire ?tv|aft[a-z]|hisense|vizio|mitv|mibox|tizen|projector|oled|qled/;
const SPEAKER = /home ?pod|audioaccessory|nest (mini|audio|hub)|google home|sonos|speaker|soundbar|soundtouch|echo|bose|jbl|marshall|denon|yamaha|heos|play:[0-9]/;

// One service: { rank, name, model, maker, kind }. The lower the rank, the
// more its name was chosen by a person.
function meaning(e) {
	let t = e.text, s = e.service, name = e.name;
	switch (s) {
	case '_googlecast._tcp': return { rank: 1, name: t.fn ?? '', model: t.md ?? '', kind: match(lc(t.md ?? ''), SPEAKER) ? 'speaker' : 'tv' };
	case '_amzn-wplay._tcp': return { rank: 1, name: t.n ?? '', model: '', maker: 'Amazon', kind: 'tv' };
	case '_airplay._tcp': return { rank: 2, name, model: t.model ?? '', maker: t.manufacturer ?? '', kind: match(lc(t.model ?? ''), /^(macbook|mac[0-9]|imac|macmini|macpro)/) ? null
		: match(lc((t.model ?? '') + ' ' + name), SPEAKER) ? 'speaker' : 'tv' };
	case '_raop._tcp': return { rank: 3, name: replace(name, /^[0-9A-Fa-f]{12}@/, ''), model: t.am ?? '' };
	case '_androidtvremote2._tcp': return { rank: 3, name, model: '', kind: 'tv' };
	case '_sonos._tcp': return { rank: 6, name: '', model: '', maker: 'Sonos', kind: 'speaker' };
	case '_ipp._tcp': case '_ipps._tcp': case '_printer._tcp': case '_pdl-datastream._tcp':
		return { rank: 4, name, model: t.ty ?? t.product ?? '', maker: t.usb_mfg ?? '', kind: 'printer' };
	case '_hap._tcp': return { rank: 5, name, model: t.md ?? '', kind: t.ci == '17' ? 'camera' : t.ci == '31' ? 'tv' : t.ci == '26' ? 'speaker' : 'iot' };
	case '_esphomelib._tcp': return { rank: 4, name: t.friendly_name ?? name, model: t.board ?? '', maker: 'ESPHome', kind: 'iot' };
	case '_shelly._tcp': return { rank: 5, name, model: t.app ?? '', maker: 'Shelly', kind: 'iot' };
	case '_hue._tcp': return { rank: 5, name, model: t.modelid ?? '', maker: 'Philips Hue', kind: 'iot' };
	case '_matter._tcp': return { rank: 9, name: '', model: '', kind: 'iot' };
	case '_axis-video._tcp': return { rank: 5, name, model: '', maker: 'Axis', kind: 'camera' };
	// Computers and phones: the name people gave them.
	case '_companion-link._tcp': return { rank: 4, name, model: t.rpmd ?? '' };
	case '_device-info._tcp': return { rank: 7, name, model: t.model ?? '' };
	case '_smb._tcp': return { rank: 7, name, model: '' };
	case '_workstation._tcp': return { rank: 8, name: replace(name, / \[[0-9a-f:]+\]$/, ''), model: '' };
	}
	return null;
}

// A name nobody chose: a serial number, a MAC address, an ID.
function is_code(n) { return !!match(n, /^[0-9A-Fa-f:._-]{8,}$/s) || !!match(n, /[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-/) || !!match(n, /^[A-Za-z]*[0-9A-F]{12}$/s); }

// Everything one device said, as one: { name, model, maker, kind }.
function sum_up(list) {
	let out = {};
	for (let m in sort(filter(list, (x) => x), (a, b) => a.rank - b.rank)) {
		let name = clean(m.name, 40);
		if (length(name) && !is_code(name)) out.name ??= name;
		for (let k in ['model', 'maker']) { let v = clean(m[k], 60); if (length(v)) out[k] ??= v; }
		if (m.kind) out.kind ??= m.kind;
	}
	return length(out) ? out : null;
}

// --- UPnP ---

function header(txt, name) {
	for (let line in split(txt, '\n')) { let p = index(line, ':'); if (p > 0 && lc(trim(substr(line, 0, p))) == name) return trim(substr(line, p + 1)); }
	return null;
}

// Where an answer says its description is. Only on the device that answered:
// it must not make the router open anything else.
function description_url(txt, ip) {
	let m = match(header(txt, 'location') ?? '', /^http:\/\/([0-9.]+)(:[0-9]{1,5})?(\/[A-Za-z0-9._~\/?=&%:+-]*)?$/s);
	return m && m[1] == ip ? m[0] : null;
}

function parse_xml(txt) {
	let get = (tag) => {
		let m = match(txt, regexp('<' + tag + '>([^<]{1,200})</' + tag + '>'));
		let v = m ? m[1] : '';
		for (let e in [['&lt;', '<'], ['&gt;', '>'], ['&quot;', '"'], ['&apos;', "'"], ['&#39;', "'"], ['&amp;', '&']]) v = join(e[1], split(v, e[0]));
		return v;
	};
	let type = lc(get('deviceType')), name = get('friendlyName'), model = get('modelName'), maker = get('manufacturer'), all = lc(join(' ', [name, model, maker, get('modelDescription')]));
	let kind = index(type, 'internetgateway') >= 0 || index(type, 'wfadevice') >= 0 ? 'router' : index(type, 'printer') >= 0 ? 'printer' : index(type, 'mediaserver') >= 0 ? 'server'
		: index(type, 'digitalsecuritycamera') >= 0 || match(all, /camera|hikvision|dahua/) ? 'camera'
		: match(all, SPEAKER) ? 'speaker' : match(all, TV) || index(type, ':dial') >= 0 || index(type, 'tvdevice') >= 0 ? 'tv' : null;
	// Many put their address behind the name: "Living Room (192.168.1.20)".
	return { rank: 6, name: replace(name, / *[-(]* *[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+.*$/, ''), model, maker, kind };
}

// --- Asking ---

function neighbours(lan) {
	let out = {};
	for (let line in split(core.sh('ip -4 neigh show dev ' + core.shq(lan)), '\n')) {
		let m = match(line, /^([0-9.]+) .*lladdr ([0-9a-f:]{17})/);
		if (m) out[m[1]] = m[2];
	}
	return out;
}

// packets: [[address, port, data]]. fetch(url) reads a description.
function read_answers(packets, macs, fetch) {
	let by = {}, seen_url = {};
	for (let p in packets) {
		let mac = macs[p[0]];
		if (!mac) continue;
		by[mac] ??= [];
		if (length(by[mac]) > 60) continue;
		if (substr(p[2], 0, 5) == 'HTTP/') {
			let url = description_url(p[2], p[0]);
			if (!url || seen_url[url] || length(seen_url) >= 40) continue;
			seen_url[url] = true;
			push(by[mac], parse_xml(fetch(url) ?? ''));
		} else for (let e in parse_dns(p[2])) push(by[mac], meaning(e));
	}
	let out = {};
	for (let mac, list in by) { let r = sum_up(list); if (r) out[mac] = r; }
	return out;
}

function fetch(url) {
	return core.sh('uclient-fetch -q -T 3 -O - ' + core.shq(url) + ' 2>/dev/null | head -c 20000');
}

function lan_ip(lan) { return match(core.sh('ip -4 -o addr show dev ' + core.shq(lan)), /inet ([0-9.]+)\//)?.[1]; }

// Ask everyone and collect the answers for a few seconds.
function ask(ip) {
	let S = require('socket'), s = S.create(S.AF_INET, S.SOCK_DGRAM), got = [];
	if (!s) return got;
	// Bound to the home address, so the questions leave on that side only.
	if (!s.bind({ family: S.AF_INET, address: ip, port: 0 })) { s.close(); return got; }
	let send = () => {
		for (let i = 0; i < length(SERVICES); i += 6)
			s.send(question(slice(SERVICES, i, i + 6)), 0, { family: S.AF_INET, address: '224.0.0.251', port: 5353 });
		s.send('M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\nMAN: "ssdp:discover"\r\nMX: 2\r\nST: upnp:rootdevice\r\n\r\n', 0,
			{ family: S.AF_INET, address: '239.255.255.250', port: 1900 });
	};
	send();
	let start = core.mono(), again = false;
	while (core.mono() - start < LISTEN && length(got) < MAX_PACKETS) {
		// Questions get lost on WiFi now and then.
		if (!again && core.mono() - start > 1.5) { again = true; send(); }
		let r = S.poll(300, [s, S.POLLIN]);
		if (!(r?.[0]?.[1] & S.POLLIN)) continue;
		let from = {}, data = s.recv(9000, 0, from);
		if (length(data) && from.address) push(got, [replace(from.address, /^::ffff:/, ''), from.port, data]);
	}
	s.close();
	return got;
}

function all() { return core.read_json(FILE, {}); }

// Remember the answers, and give devices without a name theirs.
function keep(found) {
	let old = all(), now = core.now(), c = core.cursor(), named = 0;
	for (let mac, v in found) {
		old[mac] = { ...(old[mac] ?? {}), ...v, t: now };
		let sec = 'm_' + replace(mac, /:/g, '');
		if (!v.name || c.get('doorman', sec) != 'device' || length(c.get('doorman', sec, 'hostname') ?? '')) continue;
		c.set('doorman', sec, 'hostname', v.name);
		named++;
	}
	let macs = sort(keys(old), (a, b) => old[b].t - old[a].t);
	for (let m in slice(macs, MAX)) delete old[m];
	core.write_json(FILE, old);
	if (named) { c.commit('doorman'); core.bump(); }
	return named;
}

// One round; runs in a process of its own (doorman names-scan).
function scan() {
	core.ensure_dir(core.RUN);
	let st = fs.stat(LOCK);
	if (st && core.now() - st.mtime < 60) return { error: 'already asking' };
	fs.writefile(LOCK, '');
	let r;
	try {
		let lan = core.settings().lan, ip = lan_ip(lan);
		if (!have()) r = { error: 'needs the package ucode-mod-socket' };
		else if (!ip) r = { error: 'the home network has no address' };
		else {
			let found = read_answers(ask(ip), neighbours(lan), fetch);
			r = { ok: true, found: length(found), named: keep(found) };
		}
	} catch (e) { r = { error: e.message }; }
	fs.unlink(LOCK);
	return r;
}

// Called by the watcher: once an hour, and soon after a device without any
// name came.
let next = 0, last = 0, nameless = '';
function tick() {
	let now = core.now();
	if (!next) { next = now + 60; return; }
	if (!have() || core.small()) return;
	if (now < next && now - last >= SOON) {
		let list = join(' ', map(filter(require('doorman.devices').list(), (d) => d.online && !d.name && !d.hostname), (d) => d.mac));
		if (list == nameless) return;
		nameless = list;
		if (!length(list)) return;
	} else if (now < next) return;
	last = now;
	next = now + EVERY;
	system('/usr/bin/doorman names-scan >/dev/null 2>&1 </dev/null &');
}

return { all, scan, tick, have, parse_dns, question, parse_xml, description_url, read_answers, sum_up, meaning, is_code, clean, keep };
