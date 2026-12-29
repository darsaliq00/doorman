// Doorman screen time: when a device used which site or app, and how long a
// child was online today.
//
// It gets what sites.uc works out (this device moved so many bytes for that
// site) and makes three things of it:
//   - a timeline for the devices it's turned on for: site, from, to, amount.
//     Kept 7 days, in RAM only: never on flash or in backups.
//   - minutes per family profile, for its daily internet time and app limits.
//     Used-up time pauses the profile, a used-up app is blocked (block.uc),
//     both until midnight. Extra time lifts them.
//   - alerts for profiles that have them on: an app used for the first time,
//     internet late in the evening, a way around the rules (VPN, Private DNS).
//
// Only a minute with real traffic counts, so messages arriving on a phone
// nobody uses don't add up. It stays an estimate all the same.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/screen.json';
const KEEP = '/etc/doorman/screen.json';     // minutes only, without the names of other apps
const KEEP_EVERY = 2 * 3600;
const LINES = core.RUN + '/timeline-';       // one file per day
const DAYS = 7;
const MINUTE_DAYS = 15;                      // this week and the one before
const LINE_BYTES = 20 * 1024;                // less in a minute is background
const APP_BYTES = 100 * 1024;
const TOTAL_BYTES = 150 * 1024;
const GAP = 300;                             // seconds without traffic that end a line
const BRIDGE = 3;                            // minutes: videos load in bursts
const MAX_LINES = 300;                       // per device and day
const LEARN = 86400;                         // apps of the first day aren't "new"

// Phones and computers use these by themselves.
const BACKGROUND = ['Google', 'Google Play', 'Apple', 'Windows & Microsoft', 'Tailscale'];
const VPNS = ['nordvpn.com', 'expressvpn.com', 'surfshark.com', 'protonvpn.com', 'protonvpn.ch', 'proton.me', 'cloudflareclient.com', 'windscribe.com',
	'tunnelbear.com', 'hotspotshield.com', 'mullvad.net', 'privateinternetaccess.com', 'cyberghostvpn.com', 'psiphon.ca', 'psiphon3.com', 'turbovpn.com',
	'vpngate.net', 'ipvanish.com', 'hide.me', 'urban-vpn.com', 'opera-proxy.net', 'torproject.org', 'ultrasurf.us', 'hola.org', 'supervpn.net'];

function day_key(t) { return require('doorman.history').day_key(t); }

// --- Settings ---

function as_list(v) { return type(v) == 'array' ? v : length(v ?? '') ? split(v, ' ') : []; }

// The limits and alerts in a profile's section.
function read(s) {
	let apps = [];
	for (let x in as_list(s.app_limit)) {
		let m = match(x, /^(.+)=([0-9]+)$/s);
		if (m) push(apps, { what: m[1], minutes: +m[2] });
	}
	return {
		minutes: +(s.day_minutes ?? 0), apps,
		watch: s.watch == '1', from: s.watch_from ?? '22:00', to: s.watch_to ?? '06:00',
	};
}

function counted(t) { return t.minutes > 0 || length(t.apps) > 0 || t.watch; }

// Write limits into a profile's section. Returns an error, or null.
function save(c, sec, t) {
	let mins = int(t?.minutes ?? 0), apps = {}, block = require('doorman.block'), sites = require('doorman.sites');
	if (!(mins >= 0 && mins <= 1439)) return 'the daily time must be under 24 hours';
	for (let a in t?.apps ?? []) {
		let n = int(a?.minutes ?? 0), what = a?.what;
		if (!(n >= 1 && n <= 1439)) return 'the time for an app must be 1 minute to 24 hours';
		if (!block.apps()[what]) {
			what = block.site(what);
			if (!what) return sprintf('"%s" is not a site (like example.com)', substr('' + a?.what, 0, 60));
			let name = sites.site_of(what);
			// maps.google.com can't be told from the rest of Google.
			if (name in BACKGROUND || (name != what && !(what in sites.domains(name))))
				return sprintf('%s can\'t be counted by itself, only as part of %s', what, name);
		}
		apps[what] = n;
	}
	if (length(apps) > 20) return 'up to 20 apps and sites';
	if ((mins || length(apps)) && core.small()) return 'this router has too little memory for this (small-router mode is on)';
	if (mins) c.set('doorman', sec, 'day_minutes', '' + mins); else c.delete('doorman', sec, 'day_minutes');
	if (length(apps)) c.set('doorman', sec, 'app_limit', map(sort(keys(apps)), (k) => k + '=' + apps[k]));
	else c.delete('doorman', sec, 'app_limit');
	return null;
}

function save_watch(c, sec, w) {
	let ok = (x) => match('' + x, /^([01][0-9]|2[0-3]):[0-5][0-9]$/s);
	if (!w?.on) { c.delete('doorman', sec, 'watch'); return null; }
	if (core.small()) return 'this router has too little memory for this (small-router mode is on)';
	if (!ok(w.from ?? '22:00') || !ok(w.to ?? '06:00')) return 'times must be HH:MM';
	c.set('doorman', sec, 'watch', '1');
	c.set('doorman', sec, 'watch_from', w.from ?? '22:00');
	c.set('doorman', sec, 'watch_to', w.to ?? '06:00');
	return null;
}

// What to count: devices with a timeline, and device -> profile.
function plan(c) {
	c ??= core.cursor();
	let lines = {}, pid = {}, profs = {}, names = {};
	c.foreach('doorman', 'profile', (s) => {
		let t = read(s);
		if (counted(t)) profs[s['.name']] = { name: s.name ?? '', ...t };
	});
	c.foreach('doorman', 'device', (s) => {
		if (!s.mac) return;
		names[s.mac] = s.name || s.hostname || s.mac;
		if (s.timeline == '1') lines[s.mac] = true;
		if (profs[s.profile ?? '']) pid[s.mac] = s.profile;
	});
	return { lines, pid, profs, names };
}

// Does anything here need sites.uc to look?
function needed(c) { let p = plan(c); return length(p.lines) > 0 || length(p.profs) > 0; }

function forget(mac) {
	for (let f in fs.glob(LINES + '*.json')) {
		let d = core.read_json(f, null);
		if (d?.[mac] == null) continue;
		delete d[mac];
		core.write_json(f, d);
		fs.chmod(f, 0600);
	}
}

// Turn the timeline on or off for a device (mac) or a profile's devices (id).
function set_lines(mac, id, on) {
	let c = core.cursor(), dev = require('doorman.devices'), macs = [];
	mac = mac ? dev.norm_mac(mac) : null;
	if (on && core.small()) return { error: 'this router has too little memory for this (small-router mode is on)' };
	for (let d in dev.all()) if (id ? d.profile == id : d.mac == mac) push(macs, d.mac);
	if (!length(macs)) return { error: id ? 'this profile has no devices yet' : 'unknown device' };
	for (let m in macs) {
		let s = 'm_' + replace(m, /:/g, '');
		if (on) c.set('doorman', s, 'timeline', '1'); else c.delete('doorman', s, 'timeline');
	}
	let r = null;
	if (on) { r = require('doorman.sites').wire(true); if (r.error) return r; }
	c.commit('doorman');
	require('doorman.sites').rewire();
	if (!on) for (let m in macs) forget(m);
	core.bump();
	return { ok: true, on: !!on };
}

// --- Reading what was counted ---

function empty() { return { days: {}, seen: {}, since: {}, sent: {} }; }

function load() {
	let st = core.read_json(FILE, null) ?? core.read_json(KEEP, null) ?? empty();
	for (let k, v in empty()) st[k] ??= v;
	return st;
}

// What a profile has used up today: { time, apps: [what], used, used_apps }.
function over(id, t, st) {
	let d = (st ?? load()).days[day_key(core.now())]?.[id];
	let used = d?.total ?? 0, lim = d?.lim ?? {};
	return {
		time: t.minutes > 0 && used >= t.minutes,
		apps: map(filter(t.apps, (a) => (lim[a.what] ?? 0) >= a.minutes), (a) => a.what),
		used, used_apps: lim,
	};
}

function title(what) { return require('doorman.block').apps()[what] ?? (what == require('doorman.sites').site_of(what) ? what : require('doorman.sites').site_of(what)); }

// The timeline of a device or a profile's devices, newest first.
function get(macs, day) {
	let moved = require('doorman.devices').moved(), days = [], want = {}, items = [], on = 0;
	for (let m in macs) want[m] = true;
	for (let f in fs.glob(LINES + '*.json')) { let m = match(f, /timeline-([0-9-]+)\.json$/); if (m) push(days, m[1]); }
	days = reverse(sort(days));
	if (!match('' + (day ?? ''), /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/s)) day = day_key(core.now());
	for (let m, list in core.read_json(LINES + day + '.json', {})) {
		m = moved[m] ?? m;
		if (want[m]) for (let l in list) push(items, { mac: m, site: l[0], start: l[1], end: l[2], down: l[3], up: l[4] });
	}
	sort(items, (a, b) => b.start - a.start || b.end - a.end);
	let p = plan();
	for (let m in macs) if (p.lines[m]) on++;
	return { on: on > 0, all: on == length(macs), small: core.small(), day, today: day_key(core.now()), days, items: slice(items, 0, 600), more: length(items) > 600 };
}

// A removed profile's minutes go too.
function forget_profile(id) {
	for (let f in [FILE, KEEP]) {
		let st = core.read_json(f, null);
		if (!st) continue;
		for (let d in keys(st.days ?? {})) delete st.days[d][id];
		for (let k in ['seen', 'since', 'sent']) if (st[k]) delete st[k][id];
		core.write_json(f, st);
		fs.chmod(f, 0600);
	}
}

// Every counted profile's last 7 days, for the weekly report.
function week(now) {
	let st = load(), out = [], dev = require('doorman.devices');
	for (let id, p in plan().profs) {
		let sum = 0, before = 0, apps = {}, hours = [], n = 0;
		for (let i = 0; i < 24; i++) push(hours, 0);
		for (let i = 0; i < 14; i++) {
			let d = st.days[day_key(now - i * 86400)]?.[id];
			if (!d) continue;
			if (i >= 7) { before += d.total; n++; continue; }
			sum += d.total;
			for (let a, m in d.apps ?? {}) apps[a] = (apps[a] ?? 0) + m;
			for (let h = 0; h < 24; h++) hours[h] += d.hours?.[h] ?? 0;
		}
		let busy = 0;
		for (let h = 1; h < 24; h++) if (hours[h] > hours[busy]) busy = h;
		push(out, { id, name: p.name, minutes: sum, before: n ? before : null, busiest: sum ? busy : null,
			apps: slice(sort(map(keys(apps), (a) => ({ name: a, minutes: apps[a] })), (a, b) => b.minutes - a.minutes), 0, 5) });
	}
	return out;
}

// --- The watcher's side ---

let st = null;                  // minutes, as in FILE
let day = null, lines = null;   // today's timeline
let minute = 0, buf = {};       // this minute: mac -> site -> [down, up]
let last = {};                  // "profile|key" -> its last counted minute
let odd = {}, unnamed = {};     // signs of a VPN; bytes to servers without a name
let started = 0, kept = 0;

function start(now) {
	if (st) return;
	st = load();
	started = now;
	kept = fs.stat(KEEP)?.mtime ?? 0;
}

function store(now, force) {
	core.ensure_dir(core.RUN);
	core.write_json(FILE, st);
	fs.chmod(FILE, 0600);
	if (!force && now - kept < KEEP_EVERY && now >= kept) return;
	kept = now;
	// On flash only what the limits need after a restart.
	let small = {};
	for (let d, ps in st.days) {
		small[d] = {};
		for (let id, p in ps) small[d][id] = { total: p.total, hours: p.hours, lim: p.lim };
	}
	core.ensure_dir('/etc/doorman');
	core.write_json(KEEP, { days: small });
	fs.chmod(KEEP, 0600);
}

// Add one active minute (and a short gap before it) under a key.
function tally(id, key, m, add) {
	let k = id + '|' + key, was = last[k];
	if (was == m) return;
	last[k] = m;
	add(was != null && m > was && m - was <= BRIDGE ? m - was : 1);
}

function flush_lines(cfg, now) {
	let today = day_key(minute * 60);
	if (day != today || !lines) {
		day = today;
		lines = core.read_json(LINES + day + '.json', {});
		let files = sort(fs.glob(LINES + '*.json') ?? []);
		for (let i = 0; i < length(files) - DAYS; i++) fs.unlink(files[i]);
	}
	let changed = false, moved = null, from = minute * 60;
	for (let m, sites in buf) {
		if (!cfg.lines[m]) continue;
		let list = lines[m] ??= [];
		for (let site, b in sites) {
			let open = null;
			for (let i = length(list) - 1; i >= 0 && !open; i--) if (list[i][0] == site) open = from - list[i][2] <= GAP ? list[i] : [];
			if (open && !length(open)) open = null;
			if (b[0] + b[1] < LINE_BYTES) {
				if (open) { open[3] += b[0]; open[4] += b[1]; changed = true; }
				continue;
			}
			if (open) { open[2] = from + 60; open[3] += b[0]; open[4] += b[1]; }
			else push(list, [site, from, from + 60, b[0], b[1]]);
			changed = true;
		}
		if (length(list) > MAX_LINES) {
			// The smallest finished ones go first.
			let done = sort(filter(list, (l) => from - l[2] > GAP), (a, b) => (a[3] + a[4]) - (b[3] + b[4]));
			let drop = slice(done, 0, length(list) - MAX_LINES);
			lines[m] = filter(list, (l) => !(l in drop));
		}
	}
	for (let m in keys(lines)) {
		moved ??= require('doorman.devices').moved();
		if (!cfg.lines[moved[m] ?? m]) { delete lines[m]; changed = true; }
	}
	if (!changed) return;
	core.ensure_dir(core.RUN);
	core.write_json(LINES + day + '.json', lines);
	fs.chmod(LINES + day + '.json', 0600);
}

// Which app limit a site counts for.
function matches(what, site) {
	let sites = require('doorman.sites'), list = require('doorman.block').domains(what);
	for (let d in list) if (sites.site_of(d) == site) return true;
	return false;
}

function alert_new(cfg, id, site, mac, now) {
	let p = cfg.profs[id];
	if (!p.watch || !require('doorman.sites').known(site) || site in BACKGROUND) return;
	st.since[id] ??= now;
	let seen = st.seen[id] ??= {};
	if (seen[site]) return;
	seen[site] = now;
	if (now - st.since[id] >= LEARN) core.event('new_app', { id, profile: p.name, app: site, mac, name: cfg.names[mac] });
}

function flush_minutes(cfg, now) {
	let from = minute * 60, d = null, changed = false, dev = require('doorman.devices');
	for (let m, sites in buf) {
		let id = cfg.pid[m];
		if (!id) continue;
		d ??= st.days[day_key(from)] ??= {};
		let p = d[id] ??= { total: 0, hours: map(split('000000000000000000000000', ''), () => 0), apps: {}, lim: {} };
		p.apps ??= {}; p.lim ??= {};
		let all = 0, by = {};
		for (let site, b in sites) {
			let n = b[0] + b[1];
			if (!(site in BACKGROUND)) all += n;
			for (let a in cfg.profs[id].apps) if (matches(a.what, site)) by[a.what] = (by[a.what] ?? 0) + n;
			if (n < APP_BYTES) continue;
			if (site != 'Other' && !(site in BACKGROUND) && require('doorman.sites').known(site))
				tally(id, 'app ' + site, minute, (x) => { p.apps[site] = (p.apps[site] ?? 0) + x; });
			alert_new(cfg, id, site, m, now);
			changed = true;
		}
		for (let what, n in by) if (n >= APP_BYTES) { changed = true; tally(id, 'lim ' + what, minute, (x) => { p.lim[what] = (p.lim[what] ?? 0) + x; }); }
		if (all < TOTAL_BYTES) continue;
		changed = true;
		tally(id, 'total', minute, (x) => { p.total += x; p.hours[localtime(from).hour] += x; });
		// Late: once a night, after 5 minutes of use.
		let w = cfg.profs[id];
		if (w.watch && dev.in_window({ from: w.from, to: w.to })) {
			let night = day_key(from - 43200), s = st.sent[id] ??= {};
			if (s.night != night) { s.night = night; s.late = 0; }
			if (s.late_at != minute) { s.late_at = minute; s.late++; }
			if (s.late == 5) { s.late++; core.event('night_use', { id, profile: w.name, mac: m, name: cfg.names[m] }); }
		}
	}
	let k = sort(keys(st.days));
	for (let i = 0; i < length(k) - MINUTE_DAYS; i++) delete st.days[k[i]];
	return changed;
}

// Signs that a device goes around the rules, once a day for each device.
function flush_odd(cfg, now) {
	let changed = false, today = day_key(now);
	for (let m, why in odd) {
		let id = cfg.pid[m];
		if (!id || !cfg.profs[id].watch) continue;
		let s = st.sent[id] ??= {}, sent = s.around ??= {};
		if (sent[m] == today) continue;
		sent[m] = today; changed = true;
		core.event('vpn_likely', { id, profile: cfg.profs[id].name, mac: m, name: cfg.names[m], why });
	}
	odd = {};
	return changed;
}

function flush(cfg, now) {
	if (!length(buf) && !length(odd)) return;
	flush_lines(cfg, now);
	let a = flush_minutes(cfg, now), b = flush_odd(cfg, now);
	buf = {};
	if (a || b) store(now);
}

// From sites.uc, every few seconds. add: mac -> site -> [down, up];
// ways: mac -> 'dns' or 'vpn'; bare: mac -> address -> bytes on port 443 to
// servers nobody asked the name of.
function note(add, ways, bare, now) {
	start(now);
	let cfg = plan(), m = int(now / 60);
	if (m != minute) { if (minute) flush(cfg, now); minute = m; }
	for (let mac, s in add) {
		if (!cfg.lines[mac] && !cfg.pid[mac]) continue;
		let b = buf[mac] ??= {};
		for (let site, n in s) {
			let x = b[site] ??= [0, 0];
			x[0] += n[0]; x[1] += n[1];
			if (site in VPNS) odd[mac] ??= 'vpn';
		}
	}
	for (let mac, why in ways) odd[mac] ??= why;
	// One nameless server that carries nearly everything for 10 minutes.
	for (let mac, s in add) {
		if (!cfg.profs[cfg.pid[mac] ?? '']?.watch) continue;
		let u = unnamed[mac];
		if (!u || now - u.at > 600) {
			if (u && now - started > 3600) for (let ip, n in u.to) if (n > 20971520 && n > u.all * 0.8) odd[mac] ??= 'vpn';
			u = unnamed[mac] = { at: now, all: 0, to: {} };
		}
		for (let site, n in s) u.all += n[0] + n[1];
		for (let ip, n in bare[mac] ?? {}) u.to[ip] = (u.to[ip] ?? 0) + n;
	}
}

// Every loop of the watcher: finish the minute, and act on used-up time.
function tick() {
	let cfg = plan(), now = core.now();
	if (!length(cfg.lines) && !length(cfg.profs)) {
		if (st) { st = null; lines = null; buf = {}; last = {}; odd = {}; unnamed = {}; minute = 0; }
		for (let f in fs.glob(LINES + '*.json')) fs.unlink(f);
		return;
	}
	start(now);
	let m = int(now / 60);
	if (m != minute) { if (minute) flush(cfg, now); minute = m; }
	let dev = require('doorman.devices'), today = day_key(now), hit = [], changed = false;
	for (let id, p in cfg.profs) {
		let o = over(id, p, st), s = st.sent[id] ??= {};
		if (s.day != today) { s.day = today; s.over = {}; }
		let is = {};
		if (o.time) is.time = p.minutes;
		for (let a in o.apps) is['app ' + a] = filter(p.apps, (x) => x.what == a)[0].minutes;
		for (let k, n in is) {
			if (s.over[k] == n) continue;
			changed = true; push(hit, id);
			core.event(k == 'time' ? 'time_used' : 'app_used', { id, profile: p.name, minutes: n, app: k == 'time' ? null : title(substr(k, 4)) });
		}
		// Raised or removed limits may be reached, and told, again.
		if (sprintf('%J', s.over) != sprintf('%J', is)) { s.over = is; changed = true; }
	}
	if (!changed) return;
	store(now, true);
	require('doorman.block').apply();
	dev.refresh_pauses();
	// Open connections to a blocked app would go on otherwise.
	if (length(hit)) dev.cut(map(filter(dev.all(), (d) => d.profile in hit), (d) => d.mac));
}

return { read, counted, save, save_watch, needed, set_lines, over, title, get, forget, forget_profile, week, note, tick };
