// Doorman WiFi doctor: how well each WiFi device is connected, how crowded
// the channels are around you, and which channel would be better.
'use strict';

let core = require('doorman.core');

function ubus_json(path, method, args) {
	let out = trim(core.sh(sprintf('ubus -t 25 call %s %s %s', path, method, core.shq(sprintf('%J', args ?? {})))));
	return match(out, /^[[{]/) ? core.parse_json(out, null) : null;
}

// Access-point interfaces: ifname -> { radio, ssid, channel, width, band }.
function aps() {
	let out = {};
	let st = ubus_json('network.wireless', 'status') ?? {};
	for (let radio, r in st) {
		for (let i in r.interfaces ?? []) {
			if (!i.ifname || i.config?.mode != 'ap') continue;
			out[i.ifname] = { radio, ssid: i.config?.ssid ?? '', ifname: i.ifname };
		}
	}
	let cur = null;
	for (let line in split(core.sh('iw dev 2>/dev/null'), '\n')) {
		let m = match(line, /Interface (\S+)/);
		if (m) { cur = out[m[1]]; continue; }
		if (!cur) continue;
		m = match(line, /channel ([0-9]+) \(([0-9]+) MHz\), width: ([0-9]+) MHz/);
		if (m) { cur.channel = +m[1]; cur.band = +m[2] > 4000 ? '5g' : '2g'; cur.width = +m[3]; }
	}
	return out;
}

function rating(sig) {
	if (sig == null) return 'unknown';
	if (sig >= -60) return 'great';
	if (sig >= -73) return 'good';
	if (sig >= -82) return 'weak';
	return 'bad';
}

// Every connected WiFi device with its signal and speeds.
function clients() {
	let names = {};
	for (let d in require('doorman.devices').list()) names[d.mac] = d.name || d.hostname || '';
	let out = [];
	for (let ifname, ap in aps()) {
		let cur = null;
		for (let line in split(core.sh('iw dev ' + core.shq(ifname) + ' station dump 2>/dev/null'), '\n')) {
			let m = match(line, /^Station ([0-9a-f:]{17})/);
			if (m) { cur = { mac: m[1], name: names[m[1]] ?? '', ssid: ap.ssid, band: ap.band, channel: ap.channel }; push(out, cur); continue; }
			if (!cur) continue;
			if ((m = match(line, /^\s*signal:\s*(-?[0-9]+)/))) cur.signal = +m[1];
			else if ((m = match(line, /^\s*tx bitrate:\s*([0-9.]+)/))) cur.tx_mbps = +m[1];
			else if ((m = match(line, /^\s*rx bitrate:\s*([0-9.]+)/))) cur.rx_mbps = +m[1];
			else if ((m = match(line, /^\s*connected time:\s*([0-9]+)/))) cur.connected_s = +m[1];
		}
	}
	for (let c in out) c.rating = rating(c.signal);
	sort(out, (a, b) => (a.signal ?? -200) - (b.signal ?? -200));     // weakest first
	return { clients: out };
}

const DFS = [52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144];

// Scan the air around each radio and score its channels (lower = quieter).
function scan() {
	let res = [];
	let done = {};
	let all = aps(), mine = {};
	for (let ifname, ap in all) if (length(ap.ssid)) mine[ap.ssid] = true;
	for (let ifname, ap in all) {
		if (done[ap.radio] || !ap.channel) continue;
		done[ap.radio] = true;
		let r = ubus_json('iwinfo', 'scan', { device: ifname }) ?? {};
		let nets = r.results ?? [];
		let cands = [];
		if (ap.band == '2g') cands = [1, 6, 11];
		else {
			let fl = ubus_json('iwinfo', 'freqlist', { device: ifname }) ?? {};
			for (let f in fl.results ?? [])
				if (!f.restricted && !(f.channel in DFS) && f.channel >= 36 && !f.no_ir) push(cands, f.channel);
			if (!length(cands)) cands = [36, 40, 44, 48, 149, 153, 157, 161];
			// Wide channels need a full 80 MHz block (36-48 or 149-161).
			if (ap.width >= 80) cands = filter(cands, (c) => (c >= 36 && c <= 48) || (c >= 149 && c <= 161));
		}
		let score = {}, count = {};
		for (let c in cands) { score[c] = 0; count[c] = 0; }
		for (let n in nets) {
			if (!n.channel) continue;
			let w = n.signal ? max(0, n.signal + 95) / 10 : 1;     // stronger neighbours matter more
			for (let c in cands) {
				let d = n.channel - c; if (d < 0) d = -d;
				let overlap = ap.band == '2g' ? max(0, 1 - d / 5) : (d == 0 ? 1 : (d <= 12 && ap.width >= 80 ? 0.5 : 0));
				if (overlap > 0) { score[c] += w * overlap; if (overlap >= 0.5) count[c]++; }
			}
		}
		let list = map(cands, (c) => ({ channel: c, score: int(score[c] * 10) / 10, networks: count[c] }));
		sort(list, (a, b) => a.score != b.score ? a.score - b.score : a.networks - b.networks);
		let current = filter(list, (x) => x.channel == ap.channel)[0];
		let best = list[0];
		// The networks themselves, strongest first, for the app's radar.
		let heard = map(filter(nets, (n) => n.channel && n.signal), (n) => ({ ssid: n.ssid ?? '', signal: n.signal, channel: n.channel, own: !!mine[n.ssid ?? ''] }));
		sort(heard, (a, b) => b.signal - a.signal);
		push(res, {
			radio: ap.radio, band: ap.band, ssid: ap.ssid, current: ap.channel, width: ap.width,
			neighbours: length(nets), nets: slice(heard, 0, 60), channels: list, best: best?.channel,
			better: !!(best && current && best.channel != ap.channel && best.score < current.score * 0.6),
		});
	}
	return { radios: res };
}

return { clients, scan, aps };
