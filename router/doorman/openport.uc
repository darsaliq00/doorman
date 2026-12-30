// A port forward that closes by itself after some hours, so nobody has to
// remember it. The rule stays in the list, turned off, for the next time.
// Which rules are open for a while is in Doorman's settings ("openport"
// sections): the firewall complains about options it doesn't know.
'use strict';

let core = require('doorman.core');

const MOST = 24 * 7;           // hours

function sec(id) { return 'port_' + id; }

function hours(h) {
	if (h == null || h === 0) return null;
	return match('' + h, /^[0-9]{1,3}$/s) && +h >= 1 && +h <= MOST ? +h : false;
}

// Rule id -> until when it is open.
function all() {
	let out = {};
	core.cursor().foreach('doorman', 'openport', (s) => { if (s.rule) out[s.rule] = +(s.until ?? 0); });
	return out;
}

// h: hours, or null for "until somebody closes it".
function note(id, h) {
	let c = core.cursor();
	if (h == null) { if (!c.get('doorman', sec(id))) return; c.delete('doorman', sec(id)); }
	else {
		c.set('doorman', sec(id), 'openport');
		c.set('doorman', sec(id), 'rule', id);
		c.set('doorman', sec(id), 'until', '' + (core.now() + h * 3600));
	}
	c.commit('doorman');
}

// End what still runs through a port that was just closed.
function cut(proto, port) {
	if (!match(port ?? '', /^[0-9]{1,5}$/s)) return;
	for (let p in split(proto ?? 'tcp udp', ' ')) if (p in ['tcp', 'udp']) system(sprintf('conntrack -D -p %s --orig-port-dst %s >/dev/null 2>&1', p, port));
}

// Called by the watcher every loop.
function tick() {
	let open = all(), now = core.now(), c = null, closed = [];
	for (let id, until in open) {
		c ??= core.cursor();
		// Closed or removed by hand in the meantime.
		if (c.get('firewall', id) != 'redirect' || c.get('firewall', id, 'enabled') == '0') { note(id, null); continue; }
		if (now < until) continue;
		c.set('firewall', id, 'enabled', '0');
		push(closed, { id, name: c.get('firewall', id, 'name') ?? '', port: c.get('firewall', id, 'src_dport') ?? '', proto: c.get('firewall', id, 'proto'), ip: c.get('firewall', id, 'dest_ip') ?? '' });
	}
	if (!length(closed)) return;
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
	for (let r in closed) {
		note(r.id, null);
		cut(r.proto, r.port);
		core.event('port_closed', { name: r.name, port: r.port, ip: r.ip });
	}
}

return { hours, all, note, cut, tick };
