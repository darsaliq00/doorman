// Doorman family profiles: a child's devices as one group, paused, scheduled
// and limited to certain sites together. Also bonus time (a paused device
// gets the internet back for a while) and "ask for more time": a paused
// device that opens a plain http page, as phones do by themselves when they
// join a WiFi, sees a page with a button that asks the parents.
//
// A profile is a "profile" section in /etc/config/doorman; its devices have
// its id in "profile". Bonus time is the time it ends, in "bonus_until".
//
// Homework mode closes games, films and social media for a profile until
// "homework_until"; everything else stays open (block.uc has the lists).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const ASKS = core.RUN + '/asks.json';
const PORT = 8097;
const HOME = '/www-doorman-ask';
const ASK_AGAIN = 900;          // seconds before a device can ask again
const MAX_BONUS = 720;          // minutes
const MAX_HOMEWORK = 1440;

function clean(x, n) { return substr(trim(replace('' + (x ?? ''), /[[:cntrl:]]+/g, ' ')), 0, n); }

function as_list(v) { return type(v) == 'array' ? v : length(v ?? '') ? split(v, ' ') : []; }

// Every profile: id -> { name, paused, schedule, bonus_until, blocks }.
function profiles(c) {
	let out = {}, screen = require('doorman.screen');
	c.foreach('doorman', 'profile', (s) => {
		let time = screen.read(s);
		out[s['.name']] = {
			id: s['.name'], name: s.name ?? '', paused: s.paused == '1', pause_until: s.paused == '1' ? +(s.pause_until ?? 0) : 0,
			schedule: s.sched_from ? { from: s.sched_from, to: s.sched_to, days: s.sched_days ?? '1234567' } : null,
			bonus_until: +(s.bonus_until ?? 0), speed: require('doorman.slow').read(s),
			blocks: { apps: as_list(s.block_app), sites: as_list(s.block_site) },
			safe: s.safe == '1', adult: s.adult == '1', time,
			homework_until: +(s.homework_until ?? 0), homework_youtube: s.homework_youtube == '1',
			over: screen.counted(time) ? screen.over(s['.name'], time) : { time: false, apps: [], used: 0, used_apps: {} },
		};
	});
	return out;
}

function exists(c, id) { return !!match('' + (id ?? ''), /^p_[0-9a-f]+$/s) && c.get('doorman', id) == 'profile'; }

function mac_sid(c, mac) {
	mac = require('doorman.devices').norm_mac(mac);
	let sid = mac ? 'm_' + replace(mac, /:/g, '') : null;
	return sid && c.get('doorman', sid) == 'device' ? sid : null;
}

function done(c) {
	c.commit('doorman');
	core.bump();
	let dev = require('doorman.devices');
	require('doorman.sites').rewire();
	require('doorman.block').apply();
	return dev.apply_rules() ? { ok: true } : { error: 'firewall update failed: ' + (dev.rules_error() ?? 'unknown error') };
}

// Exactly these devices are in the profile.
function set_members(c, id, macs) {
	let want = {};
	for (let m in macs ?? []) { let sid = mac_sid(c, m); if (sid) want[sid] = true; }
	let now = {};
	c.foreach('doorman', 'device', (s) => { if (s.profile == id) now[s['.name']] = true; });
	for (let sid in keys(now)) if (!want[sid]) c.delete('doorman', sid, 'profile');
	for (let sid in keys(want)) c.set('doorman', sid, 'profile', id);
}

function add(name, macs) {
	name = clean(name, 30);
	if (!length(name)) return { error: 'give a name' };
	let c = core.cursor();
	if (length(profiles(c)) >= 20) return { error: 'that\'s enough profiles (20)' };
	let id = 'p_' + trim(core.sh("head -c 4 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'"));
	c.set('doorman', id, 'profile');
	c.set('doorman', id, 'name', name);
	set_members(c, id, macs);
	let r = done(c);
	return r.error ? r : { ok: true, id };
}

// Minutes of homework from now on (0 ends it), and whether YouTube stays open.
function save_homework(c, id, h) {
	let minutes = int(h?.minutes ?? 0);
	if (!(minutes >= 0 && minutes <= MAX_HOMEWORK)) return 'minutes must be 0 to ' + MAX_HOMEWORK;
	if (type(h?.youtube) == 'bool') {
		if (h.youtube) c.set('doorman', id, 'homework_youtube', '1'); else c.delete('doorman', id, 'homework_youtube');
	}
	// Only YouTube was changed.
	if (!('minutes' in (h ?? {}))) return null;
	if (!minutes) { c.delete('doorman', id, 'homework_until'); return null; }
	let e = require('doorman.block').no_dns();
	if (e) return e;
	c.set('doorman', id, 'homework_until', '' + (core.now() + minutes * 60));
	return null;
}

// f: any of { name, paused (with minutes: for so long only), schedule, macs, blocks, speed, time, watch, safe, adult, homework }.
function set(id, f) {
	let c = core.cursor();
	f ??= {};
	if (!exists(c, id)) return { error: 'no such profile' };
	if ('name' in f) {
		let n = clean(f.name, 30);
		if (!length(n)) return { error: 'give a name' };
		c.set('doorman', id, 'name', n);
	}
	if ('macs' in f) set_members(c, id, f.macs);
	if ('paused' in f) {
		if (f.minutes != null && (!f.paused || !match('' + f.minutes, /^[0-9]{1,4}$/s) || +f.minutes < 1)) return { error: 'give the minutes, 1 to 9999' };
		c.set('doorman', id, 'paused', f.paused ? '1' : '0');
		if (f.minutes != null) c.set('doorman', id, 'pause_until', '' + (core.now() + f.minutes * 60)); else c.delete('doorman', id, 'pause_until');
		// A pause counts from now on, whatever bonus time was left.
		c.delete('doorman', id, 'bonus_until');
		if (f.paused) c.foreach('doorman', 'device', (s) => { if (s.profile == id && s.bonus_until) c.delete('doorman', s['.name'], 'bonus_until'); });
	}
	if ('schedule' in f) {
		let e = require('doorman.devices').set_schedule(c, id, f.schedule);
		if (e) return { error: e };
	}
	if ('blocks' in f) {
		let e = require('doorman.block').save(c, id, f.blocks);
		if (e) return { error: e };
	}
	let e = require('doorman.block').save_filter(c, id, f);
	if ('time' in f) e ??= require('doorman.screen').save(c, id, f.time);
	if ('watch' in f) e ??= require('doorman.screen').save_watch(c, id, f.watch);
	if ('homework' in f) e ??= save_homework(c, id, f.homework);
	if (e) return { error: e };
	// One speed limit that all its devices share (slow.uc).
	if ('speed' in f) {
		let e = require('doorman.slow').save(c, id, f.speed);
		if (e) return { error: e };
	}
	let r = done(c), dev = require('doorman.devices');
	// A limit this firewall can't load must not keep later changes from loading.
	if (r.error && f.speed) {
		require('doorman.slow').remove(c, id);
		done(c);
		return r;
	}
	if (!r.error && ('blocks' in f || 'macs' in f || 'safe' in f || 'adult' in f || 'time' in f || 'homework' in f)) dev.cut(map(filter(dev.all(), (d) => d.profile == id), (d) => d.mac));
	return r;
}

// Called by the watcher every loop: profiles that were paused for a while go on.
function expire() {
	for (let id, p in profiles(core.cursor())) if (p.pause_until && core.now() >= p.pause_until) set(id, { paused: false });
}

function del(id) {
	let c = core.cursor();
	if (!exists(c, id)) return { error: 'no such profile' };
	let name = c.get('doorman', id, 'name');
	set_members(c, id, []);
	c.delete('doorman', id);
	let r = done(c);
	require('doorman.screen').forget_profile(id);
	return r.error ? r : { ok: true, name };
}

// Internet for so many minutes from now, although paused; 0 ends it.
// For a profile (id) or one device (mac).
function bonus(t, minutes) {
	let c = core.cursor(), sec = t?.id ? (exists(c, t.id) ? t.id : null) : mac_sid(c, t?.mac);
	if (!sec) return { error: t?.id ? 'no such profile' : 'unknown device' };
	minutes = int(minutes ?? 0);
	if (!(minutes >= 0 && minutes <= MAX_BONUS)) return { error: 'minutes must be 0 to ' + MAX_BONUS };
	let now = core.now(), left = +(c.get('doorman', sec, 'bonus_until') ?? 0);
	let until = (left > now ? left : now) + minutes * 60;
	if (minutes) c.set('doorman', sec, 'bonus_until', '' + until);
	else c.delete('doorman', sec, 'bonus_until');
	let r = done(c);
	return r.error ? r : { ok: true, until: minutes ? until : 0 };
}

// --- Ask for more time ---

function ask_on(c) { return (c ?? core.cursor()).get('doorman', 'ask', 'on') == '1'; }

function asks() { return core.read_json(ASKS, {}); }

function set_ask(want) {
	let c = core.cursor();
	c.set('doorman', 'ask', 'ask');
	c.set('doorman', 'ask', 'on', want ? '1' : '0');
	if (want) {
		if (!fs.stat(HOME + '/cgi-bin/ask')) return { error: 'the page is missing: update Doorman on the router' };
		c.set('uhttpd', 'doorman_ask', 'uhttpd');
		c.set('uhttpd', 'doorman_ask', 'listen_http', ['0.0.0.0:' + PORT]);
		c.set('uhttpd', 'doorman_ask', 'home', HOME);
		c.set('uhttpd', 'doorman_ask', 'cgi_prefix', '/cgi-bin');
		c.set('uhttpd', 'doorman_ask', 'error_page', '/cgi-bin/ask');
		c.set('uhttpd', 'doorman_ask', 'no_dirlists', '1');
		c.set('uhttpd', 'doorman_ask', 'rfc1918_filter', '0');
		c.set('uhttpd', 'doorman_ask', 'max_requests', '3');
		c.set('uhttpd', 'doorman_ask', 'script_timeout', '20');
	} else c.delete('uhttpd', 'doorman_ask');
	c.commit('uhttpd');
	let r = done(c);
	system('/etc/init.d/uhttpd reload >/dev/null 2>&1');
	return r;
}

// Rule for the paused devices' plain web pages (used by devices.apply_rules).
// The router's own pages stay reachable; everything else stays cut off.
function ask_rules(lan) {
	if (!ask_on()) return '';
	return '\tchain ask_page {\n\t\ttype nat hook prerouting priority dstnat - 12; policy accept;\n' +
		sprintf('\t\tiifname "%s" ether saddr @paused fib daddr type != local tcp dport 80 redirect to :%d\n\t}\n', lan, PORT);
}

// The device at this address, when its internet is paused now.
function asker(ip) {
	ip = replace('' + (ip ?? ''), /^::ffff:/, '');
	if (!match(ip, /^[0-9a-fA-F.:]+$/s)) return null;
	let m = match(core.sh(sprintf('ip neigh show %s dev %s 2>/dev/null', ip, core.shq(core.settings().lan))), /lladdr ([0-9a-f:]{17})/);
	if (!m) return null;
	for (let d in require('doorman.devices').list()) if (d.mac == m[1]) return d;
	return null;
}

function ask(d, minutes) {
	if (!ask_on() || !d.paused_now) return { error: 'not paused' };
	if (!(minutes in [30, 60])) return { error: 'pick 30 minutes or 1 hour' };
	let all = asks(), now = core.now(), last = all[d.mac];
	if (last && now - last.time < ASK_AGAIN) return { error: 'asked already' };
	all[d.mac] = { time: now, minutes, state: 'waiting' };
	core.ensure_dir(core.RUN);
	core.write_json(ASKS, all);
	core.event('time_request', { mac: d.mac, name: d.name || d.hostname || d.mac, minutes });
	return { ok: true };
}

function answer(mac, ok, minutes) {
	mac = require('doorman.devices').norm_mac(mac);
	let all = asks(), a = mac ? all[mac] : null;
	if (!a) return { error: 'this device isn\'t asking' };
	if (a.state != 'waiting') return { error: 'somebody answered already', answered: true };
	if (ok) {
		let r = bonus({ mac }, minutes ?? a.minutes);
		if (r.error) return r;
	}
	a.state = ok ? 'yes' : 'no';
	core.write_json(ASKS, all);
	core.bump();
	return { ok: true };
}

function list() {
	let c = core.cursor(), dev = require('doorman.devices'), now = core.now(), out = [], waiting = [];
	let devs = dev.list();
	for (let id, p in profiles(c)) {
		p.macs = map(filter(devs, (d) => d.profile == id), (d) => d.mac);
		if (p.bonus_until <= now) p.bonus_until = 0;
		if (p.homework_until <= now) p.homework_until = 0;
		p.paused_now = !p.bonus_until && (p.paused || dev.in_window(p.schedule) || p.over.time);
		let mine = filter(devs, (d) => d.profile == id);
		p.timeline = length(mine) > 0 && !length(filter(mine, (d) => !d.timeline));
		for (let a in p.time.apps) { a.title = require('doorman.screen').title(a.what); a.used = p.over.used_apps[a.what] ?? 0; }
		p.used = p.over.used;
		p.over = { time: p.over.time, apps: p.over.apps };
		push(out, p);
	}
	sort(out, (a, b) => lc(a.name) < lc(b.name) ? -1 : 1);
	for (let mac, a in asks())
		if (a.state == 'waiting' && now - a.time < 3600) push(waiting, { mac, minutes: a.minutes, time: a.time });
	return { profiles: out, ask: ask_on(c), requests: waiting, apps: require('doorman.block').apps() };
}

return { profiles, exists, add, set, del, expire, bonus, list, ask_on, set_ask, ask_rules, asker, ask, asks, answer };
