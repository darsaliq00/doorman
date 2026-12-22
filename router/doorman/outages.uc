// Doorman outage log: every time the internet was down at home, with start,
// end and cause, for the app and for a complaint to the provider.
//   line       the router had no internet connection at all
//   internet   the connection was up, but nothing on the internet answered
//   off        the router itself was off (a power cut, or the plug was pulled)
// Finished outages are kept on flash (they are rare); the running one in RAM.
//
// How long the router was off: a time is saved on flash every few minutes,
// and the last one is compared with the time of the next start. Restarts
// made by the app, a schedule or an upgrade don't count.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = '/etc/doorman';
const LOG = DIR + '/outages.jsonl';
const ALIVE = DIR + '/alive';
const STATE = core.RUN + '/outage.json';
const NET = core.RUN + '/net.json';        // written by health.uc after every minute it measured
const KEEP = 300;
const ALIVE_EVERY = 300, ALIVE_EVERY_SMALL = 900;
const SETTLE = 180;                        // seconds a starting router gets to connect
const OFF_MIN = 420;                       // shorter than this is a restart, not a power cut

function on(c) { return (c ?? core.cursor()).get('doorman', 'outages', 'on') != '0'; }

function uptime() { return +(split(fs.readfile('/proc/uptime') ?? '0', ' ')[0]); }

function load() {
	let out = [];
	for (let line in split(fs.readfile(LOG) ?? '', '\n')) {
		let e = length(line) ? core.parse_json(line, null) : null;
		if (e?.start && e?.end) push(out, e);
	}
	return out;
}

function save(list) {
	core.ensure_dir(DIR);
	fs.writefile(LOG + '.tmp', join('', map(list, (e) => sprintf('%J\n', e))));
	fs.rename(LOG + '.tmp', LOG);
}

function add(e) {
	let list = load();
	push(list, e);
	save(length(list) > KEEP ? slice(list, -KEEP) : list);
}

// Does anything on the internet answer right now?
function answers() {
	for (let t in core.PING_TARGETS)
		if (system('ping -c 1 -W 2 ' + t + ' >/dev/null 2>&1') == 0) return true;
	return false;
}

// Called by the health check after each minute it measured. lost: pings
// without an answer; every ping is one second.
function measured(ok, lost) {
	let last = core.read_json(NET, {});
	core.write_json(NET, { time: core.now(), ok, lost, before: core.now() - (last.time ?? 0) < 90 && last.ok ? last.lost : 0 });
}

// Routers have no clock of their own: after a start the time is wrong until
// it was fetched from the internet. "boot" (now minus uptime) jumps when
// that happens, and times noted before are moved along.
function clock(st, now, up) {
	let boot = int(now - up);
	if (st.boot != null && (boot - st.boot > 5 || st.boot - boot > 5)) {
		let d = boot - st.boot;
		if (st.open) st.open.start += d;
		if (st.up_since) st.up_since += d;
		st.synced = true;
	}
	st.boot = boot;
}

// Once per start: was the router off, and how long? planned: the app, a
// schedule or an upgrade restarted it.
function started(planned) {
	let st = core.read_json(STATE, null) ?? {};
	let alive = +(trim(fs.readfile(ALIVE) ?? '') || 0);
	st.restart = { alive, planned: !!planned };
	core.ensure_dir(core.RUN);
	core.write_json(STATE, st);
}

// The restart can be judged once the clock is right: after the jump, or
// when the internet has worked for a while without one (the clock was right
// from the start). Without internet for 15 minutes: say it without a length.
function judge(st, now, up) {
	let r = st.restart;
	let sure = st.synced || (st.up_since && now - st.up_since >= SETTLE);
	if (!sure && up < 900) return;
	delete st.restart;
	if (r.planned) return;
	let off = sure && r.alive ? st.boot - r.alive : 0;
	if (off < OFF_MIN) { core.event('unexpected_reboot', { uptime: int(up) }); return; }
	core.event('unexpected_reboot', { uptime: int(up), off, from: r.alive, to: st.boot });
	if (on()) add({ start: r.alive, end: st.boot, cause: 'off' });
}

let last_alive = 0;
function tick() {
	let now = core.now(), up = uptime();
	let st = core.read_json(STATE, null) ?? {}, was = sprintf('%J', st);
	clock(st, now, up);
	let wan = require('doorman.system').wan_status().up;
	let net = core.read_json(NET, {});
	if (wan) {
		st.up_since ??= now;
	} else delete st.up_since;
	if (st.restart) judge(st, now, up);

	// Not while the restart is still being judged: its times may be wrong.
	if (!st.restart && now - last_alive >= (core.small() ? ALIVE_EVERY_SMALL : ALIVE_EVERY)) {
		last_alive = now;
		core.ensure_dir(DIR);
		fs.writefile(ALIVE, '' + now);
	}

	if (!on()) delete st.open;
	else if (st.open) {
		// A working line isn't enough: the internet has to answer.
		if (wan && ((net.ok && net.time > st.open.start + 60) || answers())) {
			let e = { start: st.open.start, end: now, cause: st.open.cause };
			delete st.open;
			if (e.end > e.start) add(e);
		}
	} else if (!wan) {
		if (st.seen_up || up > SETTLE) st.open = { start: st.seen_up ? now : st.boot, cause: 'line' };
	} else if (net.time && net.time != st.net && net.ok === false && now - net.time < 120 && !answers()) {
		// The whole last minute was lost, and the end of the one before.
		st.open = { start: net.time - 60 - (net.before ?? 0), cause: 'internet' };
	}
	st.net = net.time;
	if (wan && !st.open) st.seen_up = true;
	if (sprintf('%J', st) != was) { core.ensure_dir(core.RUN); core.write_json(STATE, st); }
}

function totals(list, since, now) {
	let t = { count: 0, seconds: 0, off_count: 0, off_seconds: 0 };
	for (let e in list) {
		if (e.end < since) continue;
		let s = min(e.end, now) - max(e.start, since);
		if (e.cause == 'off') { t.off_count++; t.off_seconds += s; }
		else { t.count++; t.seconds += s; }
	}
	return t;
}

function list() {
	let all = load(), now = core.now();
	let open = on() ? (core.read_json(STATE, null) ?? {}).open : null;
	let counted = open ? [...all, { ...open, end: now }] : all;
	return {
		on: on(), now, current: open ?? null,
		week: totals(counted, now - 7 * 86400, now), month: totals(counted, now - 30 * 86400, now),
		entries: slice(reverse(all), 0, 200),
	};
}

function set(want) {
	let c = core.cursor();
	c.set('doorman', 'outages', 'outages');
	c.set('doorman', 'outages', 'on', want ? '1' : '0');
	c.commit('doorman');
	return { ok: true };
}

function clear() { fs.unlink(LOG); return { ok: true }; }

return { tick, started, measured, list, set, clear, on };
