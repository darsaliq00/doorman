// Doorman network map: where each device is connected. Wired (and on which
// port), on the router's own WiFi (and which band), or behind a mesh router.
// The app draws the map from this, the device list and the live speeds.
//
// An access point on a cable is another router with its own Doorman. "self"
// (this router's own addresses) lets the app find it behind a port of the
// main router, and its own map says which devices are on it.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

// "iw dev": interface -> type and frequency.
function parse_iw(txt) {
	let out = {}, cur = null;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^\s*Interface (\S+)/);
		if (m) { cur = out[m[1]] = { type: '', mhz: 0 }; continue; }
		if (!cur) continue;
		if ((m = match(line, /^\s*type (.+)$/s))) cur.type = trim(m[1]);
		else if ((m = match(line, /^\s*channel [0-9]+ \(([0-9]+) MHz\)/))) cur.mhz = +m[1];
	}
	return out;
}

function band(mhz) { return !mhz ? null : mhz < 3000 ? '2g' : mhz < 5935 ? '5g' : '6g'; }

// "brctl showmacs": port number -> devices learned there (not the bridge's own).
function parse_showmacs(txt) {
	let out = [];
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^\s*([0-9]+)\s+([0-9a-f:]{17})\s+no\b/);
		if (m) push(out, { port: +m[1], mac: m[2] });
	}
	return out;
}

// "bridge fdb show" (iproute2), for builds without brctl.
function parse_fdb(txt) {
	let out = [];
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^([0-9a-f:]{17}) dev (\S+) .*master (\S+)/);
		if (m && !match(line, /\bpermanent\b/)) push(out, { mac: m[1], dev: m[2], br: m[3] });
	}
	return out;
}

// "iw dev X mpp dump": device -> the mesh router it is behind.
function parse_mpp(txt) {
	let out = {};
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^([0-9a-f:]{17})\s+([0-9a-f:]{17})\s/);
		if (m) out[m[1]] = m[2];
	}
	return out;
}

// "iw dev X station dump": station -> signal.
function parse_signals(txt) {
	let out = {}, cur = null;
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^Station ([0-9a-f:]{17})/);
		if (m) { cur = m[1]; continue; }
		if (cur && (m = match(line, /^\s*signal:\s+(-?[0-9]+)/))) out[cur] = +m[1];
	}
	return out;
}

function parse_arp(txt) {
	let out = {};
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^([0-9.]+)\s+\S+\s+0x[2-9a-f]\s+([0-9a-f:]{17})/);
		if (m) out[m[1]] = m[2];
	}
	return out;
}

// The port a cable is in: "lan1" for "lan1.10" (a VLAN on it), or null for
// something that isn't a port.
function port_name(dev) {
	return match(dev, /^((lan|wan|eth|sfp|port|swp|en)[a-z0-9-]*)(\.[0-9]+)?$/s)?.[1] ?? null;
}

// One port: wired, the router's WiFi, or the mesh.
function kind(port, iw) {
	let i = iw[port];
	if (i?.type == 'AP') return { via: 'wifi', band: band(i.mhz) };
	if (i?.type == 'mesh point') return { via: 'mesh' };
	return { via: 'wired', port: port_name(port) };
}

function build(iw, fdb, mpp, signals, nodes, arp) {
	let links = {};
	for (let e in fdb) links[e.mac] = kind(e.dev, iw);
	for (let mac, sig in signals) if (links[mac]?.via == 'wifi') links[mac].signal = sig;
	// Behind a mesh router: the mesh path table knows which one.
	for (let mac, node in mpp) links[mac] = { via: 'mesh', node };
	for (let n in nodes) {
		n.lan_mac = n.ip ? (arp[n.ip] ?? null) : null;
		// The mesh router itself isn't a device behind itself.
		if (n.lan_mac) delete links[n.lan_mac];
		delete links[n.mac];
	}
	return { links, nodes };
}

function bridges() {
	return filter(fs.lsdir('/sys/class/net') ?? [], (n) => fs.stat('/sys/class/net/' + n + '/bridge') != null);
}

function fdb_entries() {
	let out = [];
	if (system('command -v brctl >/dev/null 2>&1') == 0) {
		for (let br in bridges()) {
			let num = {};
			for (let p in fs.lsdir('/sys/class/net/' + br + '/brif') ?? [])
				num[hex(trim(fs.readfile('/sys/class/net/' + br + '/brif/' + p + '/port_no') ?? '0'))] = p;
			for (let e in parse_showmacs(core.sh('brctl showmacs ' + core.shq(br))))
				if (num[e.port]) push(out, { mac: e.mac, dev: num[e.port] });
		}
	}
	else out = parse_fdb(core.sh('bridge fdb show'));
	return out;
}

// This router's own addresses, and the state of the ports in use. speed: Mbit/s.
function hardware(links) {
	let net = '/sys/class/net/', self = {}, ports = {};
	for (let n in fs.lsdir(net) ?? []) {
		let mac = lc(trim(fs.readfile(net + n + '/address') ?? ''));
		if (match(mac, /^[0-9a-f:]{17}$/s) && mac != '00:00:00:00:00:00') self[mac] = true;
	}
	for (let mac, l in links) {
		if (l.via != 'wired' || !l.port || ports[l.port]) continue;
		let speed = +(trim(fs.readfile(net + l.port + '/speed') ?? '') || 0);
		ports[l.port] = { speed: speed > 0 ? speed : null };
	}
	return { self: keys(self), ports };
}

// The main router in front of an access point or switch: the way out, not one
// more device on it.
function main_router() {
	let ip = require('doorman.system').wan_status().gateway ?? '';
	if (!length(ip)) ip = require('doorman.mode').status().lan.gateway;
	return length(ip) ? { ip, mac: parse_arp(fs.readfile('/proc/net/arp'))[ip] ?? null } : null;
}

function snapshot() {
	let iw = parse_iw(core.sh('iw dev')), mpp = {}, signals = {};
	for (let name, i in iw) {
		if (i.type == 'mesh point') mpp = { ...mpp, ...parse_mpp(core.sh('iw dev ' + core.shq(name) + ' mpp dump')) };
		else if (i.type == 'AP') signals = { ...signals, ...parse_signals(core.sh('iw dev ' + core.shq(name) + ' station dump')) };
	}
	let mesh = require('doorman.mesh').status();
	let nodes = map(mesh.routers ?? [], (r) => ({ mac: r.mac, name: r.name ?? '', ip: r.ip ?? '', linked: !!r.linked, signal: r.signal }));
	let map_ = build(iw, fdb_entries(), mpp, signals, nodes, parse_arp(fs.readfile('/proc/net/arp')));
	let hw = hardware(map_.links), mode = require('doorman.mode').status().mode;
	// A switch doesn't say who is where, but it knows which sockets are in use.
	if (mode == 'switch') {
		hw.ports = {};
		for (let p in require('doorman.jacks').status(true).ports) if (p.up) hw.ports[p.id] = { speed: p.speed };
	}
	return { ...map_, ...hw, mode, main: mode == 'router' ? null : main_router() };
}

return { snapshot, build, fdb_entries, port_name, parse_iw, parse_showmacs, parse_fdb, parse_mpp, parse_signals, parse_arp, band };
