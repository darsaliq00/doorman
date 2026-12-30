// Doorman home or away: tells the app when a chosen device comes home (joins
// the network) or leaves. Off for every device until it's turned on for it.
//
// Phones sleep and drop off for a few minutes, so a device only counts as gone
// when nothing was heard from it for a while (doorman.main.presence_after, in
// minutes). The WiFi keeps a phone that walked away on its list for 5 minutes
// more, so the time counts from when it was last heard; and one that is quiet
// is asked, because a sleeping phone answers and one that left doesn't. What
// was known before a restart of the router is gone: the first finding after it
// is no news.
'use strict';

let core = require('doorman.core');

const STATE = core.RUN + '/presence.json';
const AFTER = 5, CHOICES = [3, 5, 10, 15];     // minutes
const HERE = 90;                 // heard this recently: at home
const QUIET = 50;                // seconds without a sound: ask

// Kept by the watch loop: { seen, at }, when a device was last heard. "seen" of
// a WiFi client is the last look, also when it was silent by then.
let heard = {};

function minutes(c) { let m = +(c.get('doorman', 'main', 'presence_after') ?? AFTER); return m in CHOICES ? m : AFTER; }

function set_after(m) {
	m = +(m ?? 0);
	if (!(m in CHOICES)) return { error: 'pick 3, 5, 10 or 15 minutes' };
	let c = core.cursor();
	c.set('doorman', 'main', 'presence_after', '' + m);
	c.commit('doorman');
	return { ok: true, minutes: m };
}

function tick() {
	let devs = [], c = core.cursor(), left_after = minutes(c) * 60, ask = '';
	c.foreach('doorman', 'device', (s) => { if (s.presence == '1' && s.mac) push(devs, s); });
	let old = core.read_json(STATE, {});
	if (!length(devs) && !length(old)) return;
	let dev = require('doorman.devices'), seen = dev.load_seen(), idle = dev.wifi_idle(), now = core.now(), st = {}, changed = length(old) != length(devs);
	for (let s in devs) {
		// since: when watching it began, on a clock that doesn't jump (a router
		// without a battery clock starts with the wrong time).
		if (!old[s.mac]) changed = true;
		let o = old[s.mac] ?? { since: core.mono() }, last = seen[s.mac]?.last ?? 0;
		let quiet = int((idle[s.mac] ?? 0) / 1000), ip = seen[s.mac]?.ip ?? '';
		if (heard[s.mac]?.seen !== last) heard[s.mac] = { seen: last, at: max(0, last - quiet) };
		last = heard[s.mac].at;
		if (quiet >= QUIET && match(ip, /^[0-9.]+$/s))
			ask += sprintf('ip neigh change %s lladdr %s dev %s nud probe\n', ip, s.mac, core.shq(core.settings().lan));
		let was = o.home;
		let home = now - last < HERE ? true
			: now - last >= left_after && core.mono() - o.since >= left_after ? false : was;
		// at: when that began, if it was seen to begin.
		st[s.mac] = { home, since: o.since, ...(o.at ? { at: o.at } : {}) };
		if (home === was) continue;
		changed = true;
		if (was == null) continue;
		st[s.mac].at = home ? now : last;
		core.event(home ? 'came_home' : 'left_home', { mac: s.mac, name: s.name || s.hostname || s.mac, at: home ? now : last });
	}
	if (length(ask)) system('{ ' + ask + '} >/dev/null 2>&1');
	if (!changed) return;
	core.ensure_dir(core.RUN);
	core.write_json(STATE, st);
}

return { tick, state: () => core.read_json(STATE, {}), minutes, set_after, CHOICES };
