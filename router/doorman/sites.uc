// Doorman top sites: which sites and apps each device uses most, by data.
//
// Off until it's turned on; only the owner sees it, and people with the permission 'sites'. It
// puts together two things the router already handles:
//   - dnsmasq's log of name lookups: this device asked for this name and got
//     this address
//   - the connection table: this device moved this many bytes to that address
// Only names and byte counts per day are kept, for a week, in RAM: never on
// flash or in backups, and gone after a restart or when turned off.
// Devices with their own encrypted DNS (Private DNS) or on a VPN show up as
// "Other", because the router never sees the names they look up.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

// In /tmp/log, which is there at boot: /tmp/doorman isn't yet, and dnsmasq
// doesn't start when it can't open its log. (Directly in /tmp, the kernel
// wouldn't let root empty a file that belongs to dnsmasq.)
const LOG = '/tmp/log/doorman-dns.log';
const CRON = '/etc/crontabs/root';
const FILE = core.RUN + '/sites.json';
const DAYS = 7;
const PER_DEVICE = 40;       // sites kept per device and day
const MAX_NAMES = 8000;      // remembered address -> name pairs
const MAX_READ = 1048576;

// Well-known apps that use several domains.
const APPS = {
	'YouTube': ['youtube.com', 'googlevideo.com', 'ytimg.com', 'ggpht.com', 'youtu.be', 'youtube-nocookie.com', 'youtubei.googleapis.com', 'youtube.googleapis.com'],
	'Netflix': ['netflix.com', 'nflxvideo.net', 'nflximg.net', 'nflxso.net', 'nflxext.com'],
	'WhatsApp': ['whatsapp.com', 'whatsapp.net', 'wa.me'],
	'Instagram': ['instagram.com', 'cdninstagram.com', 'threads.net', 'threads.com'],
	'Facebook': ['facebook.com', 'fbcdn.net', 'facebook.net', 'fb.com', 'messenger.com', 'fbsbx.com'],
	'TikTok': ['tiktok.com', 'tiktokcdn.com', 'tiktokv.com', 'tiktokcdn-us.com', 'ttwstatic.com', 'byteoversea.com', 'ibytedtos.com'],
	'Snapchat': ['snapchat.com', 'sc-cdn.net', 'snapkit.com', 'sc-gw.com'],
	'X (Twitter)': ['x.com', 'twitter.com', 'twimg.com', 't.co'],
	'Reddit': ['reddit.com', 'redd.it', 'redditmedia.com', 'redditstatic.com'],
	'Telegram': ['telegram.org', 't.me', 'telegram.me'],
	'Discord': ['discord.com', 'discordapp.com', 'discordapp.net', 'discord.gg', 'discord.media'],
	'Spotify': ['spotify.com', 'scdn.co', 'spotifycdn.com'],
	'Prime Video': ['primevideo.com', 'amazonvideo.com', 'aiv-cdn.net', 'aiv-delivery.net', 'pv-cdn.net'],
	'Disney+ / Hotstar': ['disneyplus.com', 'hotstar.com', 'disney-plus.net', 'bamgrid.com', 'dssott.com', 'hotstarext.com'],
	'JioCinema / Jio': ['jiocinema.com', 'jio.com', 'jiosaavn.com', 'saavncdn.com'],
	'Twitch': ['twitch.tv', 'ttvnw.net', 'jtvnw.net'],
	'Steam': ['steampowered.com', 'steamcontent.com', 'steamstatic.com', 'steamserver.net', 'steamcommunity.com', 'steamusercontent.com'],
	'PlayStation': ['playstation.com', 'playstation.net', 'sonyentertainmentnetwork.com'],
	'Xbox': ['xboxlive.com', 'xbox.com', 'xboxservices.com'],
	'Epic Games': ['epicgames.com', 'epicgames.dev', 'unrealengine.com', 'fortnite.com'],
	'Roblox': ['roblox.com', 'rbxcdn.com'],
	'PUBG / BGMI': ['pubgmobile.com', 'igamecj.com', 'battlegroundsmobileindia.com'],
	'Zoom': ['zoom.us', 'zoom.com', 'zoomgov.com'],
	'Windows & Microsoft': ['windowsupdate.com', 'microsoft.com', 'windows.com', 'live.com', 'office.com', 'office.net', 'office365.com', 'microsoftonline.com', 'msedge.net', 'bing.com', 'msn.com', 'azureedge.net', 'sharepoint.com', 'onedrive.com', 'skype.com'],
	'Apple': ['apple.com', 'icloud.com', 'mzstatic.com', 'apple-dns.net', 'cdn-apple.com', 'aaplimg.com', 'icloud-content.com'],
	'Google Play': ['play.googleapis.com', 'play-fe.googleapis.com', 'play.google.com', 'gvt1.com', 'gvt2.com'],
	'Google': ['google.com', 'googleapis.com', 'gstatic.com', 'googleusercontent.com', 'google.co.in', 'gmail.com', 'googletagmanager.com', 'googlesyndication.com', 'doubleclick.net', 'google-analytics.com', '1e100.net'],
	'Amazon': ['amazon.com', 'amazon.in', 'media-amazon.com', 'ssl-images-amazon.com', 'amazon.co.uk', 'amazon.de'],
	'ChatGPT': ['openai.com', 'chatgpt.com', 'oaistatic.com', 'oaiusercontent.com'],
	'Claude': ['claude.ai', 'anthropic.com'],
	'GitHub': ['github.com', 'githubusercontent.com', 'githubassets.com', 'github.io'],
	'Tailscale': ['tailscale.com', 'tailscale.io'],
};
let app_of = {};
for (let name, list in APPS) for (let d in list) app_of[d] = name;

function known(name) { return APPS[name] != null; }
function domains(name) { return APPS[name] ?? []; }

// "r3---sn-x.googlevideo.com" -> "YouTube"; "www.bbc.co.uk" -> "bbc.co.uk"
function site_of(name) {
	let p = split(lc(name), '.'), n = length(p);
	for (let i = n > 4 ? n - 4 : 0; i <= n - 2; i++) {
		let a = app_of[join('.', slice(p, i))];
		if (a) return a;
	}
	if (n < 2) return name;
	let three = n >= 3 && length(p[n - 1]) == 2 && p[n - 2] in ['co', 'com', 'net', 'org', 'gov', 'edu', 'ac', 'gen', 'nic', 'res', 'or', 'ne'];
	return join('.', slice(p, three ? n - 3 : n - 2));
}

// IPv6 addresses are written short in some places and in full in others.
function full6(ip) {
	let h = split(ip, '::');
	let a = length(h[0]) ? split(h[0], ':') : [], b = length(h[1] ?? '') ? split(h[1], ':') : [];
	if (length(h) == 2) while (length(a) + length(b) < 8) push(a, '0');
	return join(':', map([...a, ...b], (x) => sprintf('%04x', hex(x))));
}
function norm_ip(ip) { return index(ip, ':') >= 0 ? full6(lc(ip)) : ip; }

// Keeps the log small even when Doorman isn't running to read it.
function guard(on) {
	let old = fs.readfile(CRON) ?? '';
	let keep = filter(split(old, '\n'), (l) => length(l) && index(l, LOG) < 0);
	if (on) push(keep, sprintf('*/20 * * * * [ "$(wc -c < %s 2>/dev/null || echo 0)" -gt 4000000 ] && : > %s', LOG, LOG));
	let txt = length(keep) ? join('\n', keep) + '\n' : '';
	if (txt == old) return;
	fs.writefile(CRON, txt);
	system('/etc/init.d/cron enable >/dev/null 2>&1; /etc/init.d/cron restart >/dev/null 2>&1');
}

function enabled() { return core.cursor().get('doorman', 'main', 'sites') == '1'; }

// The timeline and the time limits (screen.uc) need the names as well. The
// top sites themselves are kept only when they are turned on.
function wanted() { return enabled() || require('doorman.screen').needed(); }

// dnsmasq writes its log to LOG while this is on; what was set before is
// remembered and put back.
function wire(on) {
	let c = core.cursor(), ids = [];
	c.foreach('dhcp', 'dnsmasq', (s) => push(ids, s['.name']));
	if (!length(ids)) return { error: 'this router has no dnsmasq, which Doorman needs for this' };
	if (on) {
		guard(true);
		if (c.get('dhcp', ids[0], 'logfacility') == LOG) {
			if (!fs.stat(LOG)) system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
			return { ok: true };
		}
		c.set('doorman', 'main', 'sites_old_queries', c.get('dhcp', ids[0], 'logqueries') ?? '');
		c.set('doorman', 'main', 'sites_old_log', c.get('dhcp', ids[0], 'logfacility') ?? '');
		for (let id in ids) { c.set('dhcp', id, 'logqueries', '1'); c.set('dhcp', id, 'logfacility', LOG); }
	} else {
		guard(false);
		let mine = filter(ids, (id) => c.get('dhcp', id, 'logfacility') == LOG);
		if (!length(mine)) return { ok: true };
		let q = c.get('doorman', 'main', 'sites_old_queries') ?? '', l = c.get('doorman', 'main', 'sites_old_log') ?? '';
		for (let id in mine) {
			if (length(q)) c.set('dhcp', id, 'logqueries', q); else c.delete('dhcp', id, 'logqueries');
			if (length(l)) c.set('dhcp', id, 'logfacility', l); else c.delete('dhcp', id, 'logfacility');
		}
		c.delete('doorman', 'main', 'sites_old_queries');
		c.delete('doorman', 'main', 'sites_old_log');
	}
	c.commit('doorman');
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
	if (!on) fs.unlink(LOG);
	return { ok: true };
}

function set(on) {
	if (on && core.small()) return { error: 'this router has too little memory for this (small-router mode is on)' };
	let r = wire(on || require('doorman.screen').needed());
	if (r.error) return r;
	let c = core.cursor();
	if (on) c.set('doorman', 'main', 'sites', '1'); else c.delete('doorman', 'main', 'sites');
	c.commit('doorman');
	if (!on) fs.unlink(FILE);
	return { ok: true, on: !!on };
}

// After a change of the limits or timelines.
function rewire() { return wire(wanted()); }

// --- The watcher's side ---

let names = {}, names_n = 0;       // "client|address" and "address" -> site
let asked = {}, asked_n = 0;       // dnsmasq's query number -> [client, site]
let flows = null;                  // connection -> [up, down, site]
let last_flows = 0, last_wire = 0;

function learn(key, site) {
	if (names[key] == null && ++names_n > MAX_NAMES) { names = {}; names_n = 1; }
	names[key] = site;
}

function read_log() {
	let st = fs.stat(LOG);
	if (!st || !st.size) return;
	let f = fs.open(LOG, 'r');
	if (!f) return;
	// After a long pause only the newest part matters.
	if (st.size > MAX_READ) f.seek(st.size - MAX_READ);
	let txt = f.read(MAX_READ) ?? '';
	f.close();
	// dnsmasq appends, so emptying the file under it is safe.
	fs.writefile(LOG, '');
	for (let line in split(txt, '\n')) {
		// Several dnsmasq write here (block.uc), each with its own numbers.
		// "... dnsmasq[1]: 812 192.168.1.5/40112 query[A] i.ytimg.com from 192.168.1.5"
		// "... dnsmasq[1]: 812 192.168.1.5/40112 reply i.ytimg.com is 142.250.1.2"
		let i = index(line, ']: ');
		if (i < 0) continue;
		let w = split(substr(line, i + 3), ' ');
		if (length(w) < 5) continue;
		let nr = substr(line, rindex(substr(line, 0, i), '['), 12) + w[0];
		if (substr(w[2], 0, 6) == 'query[') {
			if (++asked_n > 4000) { asked = {}; asked_n = 1; }
			asked[nr] = [norm_ip(split(w[1], '/')[0]), site_of(w[3])];
		} else if (w[4] == 'is' && w[5] && asked[nr] && match(w[5], /^[0-9a-fA-F.:]+$/s) && match(w[5], /[.:]/)) {
			let q = asked[nr], ip = norm_ip(w[5]);
			learn(q[0] + '|' + ip, q[1]);
			learn(ip, q[1]);
		}
	}
}

function neighbours() {
	let out = {};
	for (let line in split(core.sh('ip neigh show 2>/dev/null'), '\n')) {
		let m = match(line, /^([0-9a-fA-F.:]+) dev [^ ]+ .*lladdr ([0-9a-f:]{17})/);
		if (m) out[norm_ip(m[1])] = m[2];
	}
	return out;
}

function is_local(ip) {
	return !!match(ip, /^(10\.|127\.|169\.254\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.|100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.|2(2[4-9]|3[0-9])\.|255\.|f[cdef][0-9a-f][0-9a-f]:|0000:)/);
}

// "ipv4     2 tcp      6 7439 ..." -> "tcp"
function line_proto(line) { return match(line, /^[^ ]+ +[0-9]+ +([^ ]+)/)?.[1] ?? ''; }

function read_flows(now) {
	let macs = neighbours(), next = {}, add = {}, ways = {}, bare = {};
	let f = fs.open('/proc/net/nf_conntrack', 'r');
	if (!f) return;
	for (let line = f.read('line'); length(line); line = f.read('line')) {
		// The first src/dst/ports are the device's side, the second set the answer's.
		let src = null, dst = null, sp = '', dp = '', up = null, down = null, w = split(line, ' ');
		for (let x in w) {
			if (src == null && substr(x, 0, 4) == 'src=') src = substr(x, 4);
			else if (dst == null && substr(x, 0, 4) == 'dst=') dst = substr(x, 4);
			else if (sp == '' && substr(x, 0, 6) == 'sport=') sp = substr(x, 6);
			else if (dp == '' && substr(x, 0, 6) == 'dport=') dp = substr(x, 6);
			else if (substr(x, 0, 6) == 'bytes=') { if (up == null) up = +substr(x, 6); else down ??= +substr(x, 6); }
		}
		if (src == null || dst == null || up == null || down == null || !macs[src] || is_local(dst)) continue;
		let proto = line_proto(line), mac = macs[src], key = join(' ', [proto, src, dst, sp, dp]);
		let old = flows?.[key];
		let site = old?.[2] ?? names[src + '|' + dst] ?? names[dst] ?? null;
		let du = old && up >= old[0] ? up - old[0] : up, dd = old && down >= old[1] ? down - old[1] : down;
		next[key] = [up, down, site];
		if (flows && (du > 0 || dd > 0)) {
			let b = (add[mac] ??= {})[site ?? 'Other'] ??= [0, 0];
			b[0] += dd; b[1] += du;
			// Private DNS, WireGuard and OpenVPN have ports of their own.
			if (dd > 0 && dp == '853') ways[mac] ??= 'dns';
			else if (dd > 0 && ((proto == 'udp' && dp == '51820') || dp == '1194')) ways[mac] = 'vpn';
			if (site == null && dp == '443') { let u = bare[mac] ??= {}; u[dst] = (u[dst] ?? 0) + du + dd; }
		}
	}
	f.close();
	flows = next;
	if (!length(add)) return;
	require('doorman.screen').note(add, ways, bare, now);
	if (!enabled()) return;

	let data = core.read_json(FILE, {}), day = require('doorman.history').day_key(now);
	let today = data[day] ??= {};
	for (let mac, s in add) {
		let dev = today[mac] ??= {};
		for (let name, b in s) { let d = dev[name] ??= [0, 0]; d[0] += b[0]; d[1] += b[1]; }
		let k = keys(dev);
		if (length(k) > PER_DEVICE * 2) {
			sort(k, (x, y) => (dev[y][0] + dev[y][1]) - (dev[x][0] + dev[x][1]));
			for (let x in slice(k, PER_DEVICE)) delete dev[x];
		}
	}
	let days = sort(keys(data));
	for (let i = 0; i < length(days) - DAYS; i++) delete data[days[i]];
	core.write_json(FILE, data);
	fs.chmod(FILE, 0600);
}

// Called by the watcher every loop.
function tick() {
	if (!wanted()) {
		if (fs.stat(LOG)) wire(false);
		if (flows) { flows = null; names = {}; names_n = 0; asked = {}; asked_n = 0; }
		return;
	}
	let now = core.now();
	if (!fs.stat(LOG) && now - last_wire > 600) { last_wire = now; wire(true); }
	read_log();
	// What a connection moved after the last look before it closed isn't
	// counted, so look often, unless there are very many connections.
	let every = length(flows ?? {}) > 2000 ? 30 : 8;
	if (now - last_flows < every && now >= last_flows) return;
	last_flows = now;
	read_flows(now);
	// Turned off in the middle of this: leave nothing behind.
	if (!enabled()) fs.unlink(FILE);
}

// One device's sites (or everyone's together): today and the last 7 days.
function get(mac) {
	if (!enabled()) return { on: false, small: core.small() };
	let data = core.read_json(FILE, {}), today = require('doorman.history').day_key(core.now()), moved = require('doorman.devices').moved();
	let sum = (days) => {
		let s = {};
		for (let d in days) for (let m, sites in data[d] ?? {}) {
			if (mac && (moved[m] ?? m) != mac) continue;
			for (let name, b in sites) { let t = s[name] ??= [0, 0]; t[0] += b[0]; t[1] += b[1]; }
		}
		return slice(sort(map(keys(s), (n) => ({ name: n, down: s[n][0], up: s[n][1] })),
			(a, b) => (b.down + b.up) - (a.down + a.up)), 0, 25);
	};
	return { on: true, today: sum([today]), week: sum(keys(data)) };
}

function forget(mac) {
	let data = core.read_json(FILE, null);
	if (!data) return;
	for (let d in keys(data)) delete data[d][mac];
	core.write_json(FILE, data);
}

return { enabled, wanted, set, wire, rewire, tick, get, forget, site_of, known, domains, full6, LOG };
