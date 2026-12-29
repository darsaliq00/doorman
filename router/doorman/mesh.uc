// Doorman mesh: more routers joined over encrypted 802.11s WiFi. This is the
// main router's side: is it ready, set it up, which routers are linked, and
// the settings a new router needs. The work is done by mesh.sh, which the app
// also runs on the second router over SSH.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const SEC = 'dmmesh';
const SCRIPT = '/usr/share/doorman/mesh.sh';
const JOB = core.RUN + '/mesh.job';
const LINK = core.RUN + '/mesh.link';            // main-link, for a new router on a cable
const LINK_CLOSE = '/tmp/doorman-link/close';
const JOB_MAX = 600;      // seconds; a job without an end after this is dead

// mesh.sh prints @@ lines: the last step, what it found, and how it ended.
function parse_job(txt) {
	let out = { state: 'running', step: '' }, info = {}, keys = [];
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^@@(step|fail|done|info) ?(.*)$/s);
		if (!m) continue;
		if (m[1] == 'info') {
			let kv = match(m[2], /^([a-z_]+)=(.*)$/s);
			if (kv?.[1] == 'hostkey') push(keys, kv[2]);
			else if (kv) info[kv[1]] = kv[2];
		}
		else if (m[1] == 'step') out.step = m[2];
		else if (m[1] == 'done') out.state = 'done';
		else { out.state = 'failed'; out.error = m[2]; }
	}
	if (length(info)) out.info = info;
	if (length(keys)) out.hostkeys = keys;
	return out;
}

function job(file) {
	let st = fs.stat(file);
	if (!st) return null;
	let out = parse_job(fs.readfile(file));
	if (out.state == 'running' && core.now() - st.mtime > JOB_MAX)
		out = { state: 'failed', step: out.step, error: 'it stopped without a result' };
	return out;
}

function start(action, file) {
	if (job(JOB)?.state == 'running' || job(LINK)?.state == 'running') return { error: 'the mesh is already being set up' };
	core.ensure_dir(core.RUN);
	fs.writefile(file, '');
	system(sprintf('setsid sh %s %s > %s 2>&1 </dev/null &', SCRIPT, action, file));
	return { ok: true };
}

// The app is done with the new router (ok: it has its own address now), or gave up.
function link_close(ok) {
	if (job(LINK)?.state != 'running') return { ok: true };
	fs.writefile(LINK_CLOSE, ok ? 'ok' : 'stop');
	return { ok: true };
}

// The live mesh interface ("iw dev" lists a type under each interface).
function parse_mesh_if(txt) {
	let name = null;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^\s*Interface (\S+)/);
		if (m) name = m[1];
		else if (match(line, /^\s*type mesh point/)) return name;
	}
	return null;
}

function nodes(c) {
	let out = {};
	c.foreach('doorman', 'mesh_node', (s) => {
		if (s.mac) out[s.mac] = { id: s['.name'], name: s.name ?? '', ip: s.ip ?? '' };
	});
	return out;
}

// "iw station dump" of the mesh interface: one block per linked router.
function parse_stations(txt) {
	let out = [], cur = null;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^Station ([0-9a-f:]{17})/);
		if (m) { cur = { mac: m[1], linked: false }; push(out, cur); continue; }
		if (!cur) continue;
		if ((m = match(line, /^\s*signal:\s+(-?[0-9]+)/)) != null) cur.signal = +m[1];
		else if ((m = match(line, /^\s*tx bitrate:\s+([0-9.]+)/)) != null) cur.tx_mbit = int(+m[1]);
		else if ((m = match(line, /^\s*rx bitrate:\s+([0-9.]+)/)) != null) cur.rx_mbit = int(+m[1]);
		else if (match(line, /^\s*mesh plink:\s+ESTAB/)) cur.linked = true;
	}
	return out;
}

function is_on(c) { return c.get('wireless', SEC) == 'wifi-iface' && c.get('wireless', SEC, 'disabled') != '1'; }

function status() {
	let c = core.cursor(), ifn = parse_mesh_if(core.sh('iw dev')), known = nodes(c), seen = {}, list = [];
	for (let p in (ifn ? parse_stations(core.sh('iw dev ' + core.shq(ifn) + ' station dump')) : [])) {
		seen[p.mac] = true;
		push(list, { ...p, name: known[p.mac]?.name ?? '', ip: known[p.mac]?.ip ?? '' });
	}
	for (let mac, n in known) if (!seen[mac]) push(list, { mac, linked: false, name: n.name, ip: n.ip });
	let r = c.get('wireless', SEC, 'device');
	return { on: is_on(c), up: !!ifn, channel: r ? (c.get('wireless', r, 'channel') ?? '') : '', routers: list,
		job: job(JOB), link: job(LINK) };
}

// --- An address for the new router ---

function ip_num(s) {
	let m = match('' + (s ?? ''), /^([0-9]+)\.([0-9]+)\.([0-9]+)\.([0-9]+)/);
	return m ? +m[1] * 16777216 + +m[2] * 65536 + +m[3] * 256 + +m[4] : null;
}

function ip_str(n) { return sprintf('%d.%d.%d.%d', (n >> 24) & 255, (n >> 16) & 255, (n >> 8) & 255, n & 255); }

// From the top of the network down, outside the DHCP range and not used by
// any device Doorman has ever seen.
function candidates(l, used) {
	let ip = ip_num(l.ipaddr), mask = ip_num(l.netmask), out = [];
	if (ip == null || mask == null) return out;
	let net = ip & mask, top = net + (4294967295 - mask);
	let from = net + l.dhcp.start, to = from + l.dhcp.limit - 1;
	for (let n = top - 1; n > net && n > top - 255; n--) {
		if (n == ip || (n >= from && n <= to) || used[ip_str(n)]) continue;
		push(out, ip_str(n));
	}
	return out;
}

// Addresses in the ARP table that answered (flags 0x2, or fixed ones).
function arp_used(txt) {
	let used = {};
	for (let line in split(txt ?? '', '\n')) {
		let f = split(trim(line), /\s+/);
		if (match(f[0] ?? '', /^[0-9.]+$/s) && f[2] != '0x0') used[f[0]] = true;
	}
	return used;
}

function free_ip(l) {
	let used = arp_used(fs.readfile('/proc/net/arp'));
	for (let d in require('doorman.devices').list()) if (d.ip) used[d.ip] = true;
	for (let h in l.fixed) if (h.ip) used[h.ip] = true;
	for (let mac, n in nodes(core.cursor())) if (n.ip) used[n.ip] = true;
	// The network itself has the last word: a device that is on answers the
	// ping, or at least the ARP question before it.
	for (let ip in slice(candidates(l, used), 0, 8)) {
		if (system('ping -c1 -W1 ' + ip + ' >/dev/null 2>&1') == 0) continue;
		if (arp_used(fs.readfile('/proc/net/arp'))[ip]) continue;
		return ip;
	}
	return null;
}

function lan_mac(c) {
	return trim(fs.readfile('/sys/class/net/' + (c.get('network', 'lan', 'device') ?? 'br-lan') + '/address') ?? '');
}

// What the app needs before it talks to the new router. No passwords.
function plan() {
	let l = require('doorman.lan').get();
	if (!length(l.ipaddr)) return { error: 'this router has no fixed address, so it can\'t be the main router of a mesh' };
	if (!l.dhcp.enabled) return { error: 'this router doesn\'t give out addresses (DHCP is off). Add mesh routers from your main router.' };
	let ip = free_ip(l);
	if (!ip) return { error: 'no free address outside the DHCP range. Make the range smaller first (Router, Addresses given out).' };
	// Can this router prepare the new one over a cable by itself?
	let why = trim(core.sh('sh ' + SCRIPT + ' link-problem') ?? '');
	return { main_ip: l.ipaddr, netmask: l.netmask, main_mac: lan_mac(core.cursor()), node_ip: ip, now: core.now(),
		auto: why == '', auto_why: why };
}

// Neighbours on the same 2.4 GHz channel slow each other down.
function other_2g(ch) { return ch <= 4 ? '6' : ch <= 8 ? '11' : '1'; }

// Everything the new router gets, WiFi passwords included (the app passes it
// on over SSH and keeps nothing).
function profile() {
	let c = core.cursor();
	if (!is_on(c)) return { error: 'set up the mesh on this router first' };
	let r = c.get('wireless', SEC, 'device'), wifi = [], skipped = [], bands = {}, ch2 = '6';
	for (let x in require('doorman.wifi').radios()) {
		if (!x.enabled) continue;
		bands[x.id] = x.band;
		if (x.band == '2g') ch2 = other_2g(+(x.live_channel ?? 0) || +x.channel || 1);
	}
	c.foreach('wireless', 'wifi-iface', (s) => {
		if ((s.mode ?? 'ap') != 'ap' || s.disabled == '1' || !bands[s.device]) return;
		// Only the home network: others need their own path through the mesh.
		// WPA-Enterprise needs its login server's settings.
		if (s.network != 'lan' || match(s.encryption ?? '', /^wpa/)) { push(skipped, s.ssid ?? ''); return; }
		push(wifi, { band: bands[s.device], ssid: s.ssid ?? '', encryption: s.encryption ?? 'none', key: s.key ?? '',
			hidden: s.hidden ?? '', isolate: s.isolate ?? '', ieee80211w: s.ieee80211w ?? '' });
	});
	return {
		main_ip: require('doorman.lan').get().ipaddr, main_mac: lan_mac(c), channel_2g: ch2, wifi, skipped,
		mesh: { id: c.get('wireless', SEC, 'mesh_id'), key: c.get('wireless', SEC, 'key'),
			channel: c.get('wireless', r, 'channel') ?? '36', htmode: c.get('wireless', r, 'htmode') ?? 'VHT80',
			country: c.get('wireless', r, 'country') ?? '' },
	};
}

// Remember a joined router by name, and let it through as a known device.
function node_add(f) {
	const MAC = /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s;
	let mac = lc(trim('' + (f.mac ?? ''))), lan = lc(trim('' + (f.lan_mac ?? '')));
	if (!match(mac, MAC) || !match(lan, MAC) || ip_num(f.ip) == null) return { error: 'bad mac or address' };
	let name = substr(replace(trim('' + (f.name ?? '')), /[[:cntrl:]]/g, ''), 0, 40) || 'Mesh router';
	let c = core.cursor(), id = 'mesh_' + replace(lan, /:/g, '');
	c.set('doorman', id, 'mesh_node');
	c.set('doorman', id, 'mac', mac);
	c.set('doorman', id, 'ip', ip_str(ip_num(f.ip)));
	c.set('doorman', id, 'name', name);
	c.commit('doorman');
	let r = require('doorman.devices').add(lan, name, 'approved');
	return r.error ? r : { ok: true };
}

function node_del(mac) {
	let c = core.cursor(), id = nodes(c)[lc('' + (mac ?? ''))]?.id;
	if (!id) return { error: 'no such mesh router' };
	c.delete('doorman', id);
	c.commit('doorman');
	return { ok: true };
}

// The radio the mesh runs on: changing its channel would cut the others off.
function uses_radio(c, radio) { return is_on(c) && c.get('wireless', SEC, 'device') == radio; }

return { status, plan, profile, node_add, node_del, uses_radio,
	setup: () => start('main-setup', JOB), remove: () => start('main-remove', JOB),
	link: () => start('main-link', LINK), link_close,
	parse_job, parse_mesh_if, parse_stations, candidates, arp_used, other_2g };
