// Doorman home or away: tells the app when a chosen device comes home (joins
// the network) or leaves. Off for every device until it's turned on for it.
//
// Phones sleep and drop off for a few minutes, so a device only counts as
// gone when it wasn't seen for LEFT_AFTER seconds. What was known before a
// restart of the router is gone: the first finding after it is no news.
'use strict';

let core = require('doorman.core');

const STATE = core.RUN + '/presence.json';
const LEFT_AFTER = 600;
const HERE = 60;                 // seen this recently: at home

function tick() {
	let devs = [];
	core.cursor().foreach('doorman', 'device', (s) => { if (s.presence == '1' && s.mac) push(devs, s); });
	let old = core.read_json(STATE, {});
	if (!length(devs) && !length(old)) return;
	let seen = require('doorman.devices').load_seen(), now = core.now(), st = {}, changed = length(old) != length(devs);
	for (let s in devs) {
		// since: when watching it began, on a clock that doesn't jump (a router
		// without a battery clock starts with the wrong time).
		if (!old[s.mac]) changed = true;
		let o = old[s.mac] ?? { since: core.mono() }, last = seen[s.mac]?.last ?? 0;
		let was = o.home;
		let home = now - last < HERE ? true
			: now - last >= LEFT_AFTER && core.mono() - o.since >= LEFT_AFTER ? false : was;
		st[s.mac] = { home, since: o.since };
		if (home === was) continue;
		changed = true;
		if (was == null) continue;
		core.event(home ? 'came_home' : 'left_home', { mac: s.mac, name: s.name || s.hostname || s.mac, at: home ? now : last });
	}
	if (!changed) return;
	core.ensure_dir(core.RUN);
	core.write_json(STATE, st);
}

return { tick };
