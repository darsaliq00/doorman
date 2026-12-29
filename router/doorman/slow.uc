// Doorman speed limits: a device's internet download and upload held under a
// number of kbit/s, by dropping what goes over it (nftables "limit"), so no
// extra packages and no traffic shaper to clash with SQM. A family profile
// can have one too: its devices share it.
//
// Upload is matched on the device's MAC. Download has no MAC to match yet
// where the router forwards it, so the addresses the device sends from (IPv4
// and IPv6) are noted in a set and its download is matched on those. Traffic
// inside the LAN and the router's own pages don't pass here and stay fast.
//
// A limit counts always, until a time ("slow for an hour"), or only between
// two times of the day; the watch loop reloads the rules when that changes.
'use strict';

const MIN = 64, MAX = 10000000;      // kbit/s
const MAX_MINUTES = 1440;

// Take the limit out of a section.
function remove(c, sec) {
	for (let o in ['down', 'up', 'off', 'until', 'from', 'to', 'days']) c.delete('doorman', sec, 'speed_' + o);
}

// The limit in a device's or profile's config section, or null. active: it
// counts right now.
function read(s) {
	let down = +(s.speed_down ?? 0), up = +(s.speed_up ?? 0);
	if (!(down > 0 || up > 0)) return null;
	let core = require('doorman.core');
	let until = +(s.speed_until ?? 0);
	// A limit whose time ran out is kept, but off.
	let on = s.speed_off != '1' && (!until || until > core.now());
	let sch = s.speed_from && s.speed_to ? { from: s.speed_from, to: s.speed_to, days: s.speed_days ?? '1234567' } : null;
	return { down, up, on, until: on ? until : 0, schedule: sch,
		active: on && (!sch || require('doorman.devices').in_window(sch)) };
}

// Write { down, up, on } (kbit/s, 0 = no limit that way), or null to remove.
// With minutes: only for so long from now. With schedule { from, to, days }:
// only between those times. Returns an error, or null.
function save(c, sec, l) {
	let v = {};
	for (let k in ['down', 'up']) {
		v[k] = int(l?.[k] ?? 0);
		if (type(v[k]) != 'int' || v[k] < 0 || v[k] > MAX || (v[k] > 0 && v[k] < MIN))
			return sprintf('speeds must be between %d kbit/s and %d Gbit/s', MIN, MAX / 1000000);
	}
	let some = v.down || v.up, minutes = some ? int(l.minutes ?? 0) : 0, sch = some ? l.schedule : null;
	if (type(minutes) != 'int' || minutes < 0 || minutes > MAX_MINUTES) return 'minutes must be 0 to ' + MAX_MINUTES;
	if (sch) {
		let ok = (x) => match('' + (x ?? ''), /^([01][0-9]|2[0-3]):[0-5][0-9]$/s);
		if (!ok(sch.from) || !ok(sch.to)) return 'times must be HH:MM';
		if (sch.from == sch.to) return 'the two times are the same';
	}
	remove(c, sec);
	for (let k in ['down', 'up']) if (v[k]) c.set('doorman', sec, 'speed_' + k, '' + v[k]);
	if (some && l.on === false) c.set('doorman', sec, 'speed_off', '1');
	if (minutes) c.set('doorman', sec, 'speed_until', '' + (require('doorman.core').now() + minutes * 60));
	if (sch) {
		c.set('doorman', sec, 'speed_from', sch.from);
		c.set('doorman', sec, 'speed_to', sch.to);
		c.set('doorman', sec, 'speed_days', replace('' + (sch.days ?? '1234567'), /[^1-7]/g, '') || '1234567');
	}
	return null;
}

// The limits that count right now: [{ id, down, up, macs }].
function active(devs, profs, norm_mac) {
	let out = [], done = {};
	for (let d in devs) {
		let mac = norm_mac(d.mac);
		if (!mac || !d.speed?.active || done[mac]) continue;
		done[mac] = true;
		push(out, { id: replace(mac, /:/g, ''), down: d.speed.down, up: d.speed.up, macs: [mac] });
	}
	for (let id, p in profs ?? {}) {
		if (!p.speed?.active) continue;
		let macs = {};
		for (let d in devs) if (d.profile == id && norm_mac(d.mac)) macs[norm_mac(d.mac)] = true;
		if (length(macs)) push(out, { id, down: p.speed.down, up: p.speed.up, macs: sort(keys(macs)) });
	}
	return out;
}

// Changes whenever other limits start or stop counting.
function key(devs, profs, norm_mac) {
	return join(' ', sort(map(active(devs, profs, norm_mac), (l) => l.id)));
}

// The rules, for Doorman's own table (devices.apply_rules).
function rules(devs, profs, norm_mac, lan) {
	let sets = '', chains = '', note = '', up = '', down = '';
	// The burst is what may pass at once: a fifth of a second's worth, and
	// never so little that a few full packets already go over it.
	let over = (kbit) => {
		let rate = int(kbit * 125);
		return sprintf('limit rate over %d bytes/second burst %d bytes counter drop comment "doorman: speed"', rate, max(int(rate / 5), 15000));
	};
	for (let l in active(devs, profs, norm_mac)) {
		let from = sprintf('\t\tiifname "%s" ether saddr { %s }', lan, join(', ', l.macs));
		if (l.up) up += sprintf('%s %s\n', from, over(l.up));
		if (!l.down) continue;
		sets += sprintf('\tset slow4_%s { type ipv4_addr; size 1024; flags dynamic,timeout; timeout 10m; }\n', l.id) +
			sprintf('\tset slow6_%s { type ipv6_addr; size 1024; flags dynamic,timeout; timeout 10m; }\n', l.id);
		// One bucket for both address kinds, so it isn't twice the speed.
		chains += sprintf('\tchain slow_%s {\n\t\t%s\n\t}\n', l.id, over(l.down));
		note += sprintf('%s update @slow4_%s { ip saddr }\n%s update @slow6_%s { ip6 saddr }\n', from, l.id, from, l.id);
		down += sprintf('\t\toifname "%s" ip daddr @slow4_%s jump slow_%s\n', lan, l.id, l.id) +
			sprintf('\t\toifname "%s" ip6 daddr @slow6_%s jump slow_%s\n', lan, l.id, l.id);
	}
	if (!length(up) && !length(down)) return '';
	return sets + chains + '\tchain slow {\n\t\ttype filter hook forward priority filter - 3; policy accept;\n' + note + up + down + '\t}\n';
}

// Offloaded connections skip the firewall, and with it these limits. Turning
// offloading off goes through the usual change that undoes itself unless the
// app confirms it still reaches the router.
function offload_off() {
	return require('doorman.core').apply(['firewall'], ['/etc/init.d/firewall reload'], (c) => {
		c.foreach('firewall', 'defaults', (s) => {
			c.set('firewall', s['.name'], 'flow_offloading', '0');
			c.set('firewall', s['.name'], 'flow_offloading_hw', '0');
		});
	});
}

return { read, save, remove, key, rules, offload_off };
