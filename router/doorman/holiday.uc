// Holiday mode: the house looks after itself. The guest WiFi is off, a device
// that was never here before is blocked right away without asking anybody, and
// a short report comes every morning (weekly.uc) over the alerts that the
// router sends. It ends by itself on the day that was picked, or by hand.
'use strict';

let core = require('doorman.core');

const YEAR = 366 * 86400;

function conf(c) {
	let g = (o) => c.get('doorman', 'holiday', o);
	return { on: g('on') == '1', since: +(g('since') ?? 0), until: +(g('until') ?? 0), guest: g('guest_was') == '1' };
}

function on() { return conf(core.cursor()).on; }

// Devices that were stopped while nobody was home.
function stopped(since) {
	return map(filter(require('doorman.devices').all(), (d) => d.state == 'blocked' && d.first_seen >= since),
		(d) => ({ mac: d.mac, name: d.name || d.hostname || '', time: d.first_seen }));
}

function status() {
	let f = conf(core.cursor()), p = require('doorman.push').conf(core.cursor());
	return { on: f.on, since: f.since, until: f.until, report: p.on, guest: f.guest, stopped: f.since ? stopped(f.since) : [] };
}

function write(v) {
	let c = core.cursor();
	c.set('doorman', 'holiday', 'holiday');
	for (let k, x in v) if (x == null) c.delete('doorman', 'holiday', k); else c.set('doorman', 'holiday', k, '' + x);
	c.commit('doorman');
}

// f: { on, until }: until is a time in seconds, or 0 for "until I turn it off".
// Turning the guest WiFi off or on again waits for a yes, like any WiFi change.
function set(f) {
	let was = conf(core.cursor()), now = core.now(), wifi = require('doorman.wifi'), r = { ok: true };
	if (!f.on) {
		if (!was.on) return r;
		if (was.guest) { r = wifi.guest_enable(true); if (r.error && r.error != 'guest network not set up') return r; if (r.error) r = { ok: true }; }
		write({ on: 0, until: null, guest_was: null });
		core.event('holiday', { on: false });
		return r;
	}
	let until = int(+(f.until ?? 0)) || 0;
	if (until && (until <= now || until > now + YEAR)) return { error: 'pick a day in the future, within a year' };
	if (was.on) { write({ until: until || null }); return r; }
	let g = wifi.guest_status(false);
	if (g.exists && g.enabled) { r = wifi.guest_enable(false); if (r.error) return r; }
	write({ on: 1, since: now, until: until || null, guest_was: g.exists && g.enabled ? 1 : null });
	core.event('holiday', { on: true, until });
	return r;
}

// Called by the watcher every loop: over on the day that was picked. Nobody is
// there to say yes, so the guest WiFi just comes back (as with its timer).
function tick() {
	let c = core.cursor(), f = conf(c);
	if (!f.on || !f.until || core.now() < f.until) return;
	if (f.guest) {
		let n = 0;
		c.foreach('wireless', 'wifi-iface', (s) => { if (s.network == 'guest') { c.set('wireless', s['.name'], 'disabled', '0'); n++; } });
		if (n) { c.commit('wireless'); system('wifi reload >/dev/null 2>&1'); }
	}
	write({ on: 0, until: null, guest_was: null });
	core.event('holiday', { on: false, by_itself: true });
}

return { on, status, set, tick, stopped };
