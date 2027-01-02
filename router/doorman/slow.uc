// Doorman speed limits: a device's internet download and upload held under a
// number of kbit/s: download by letting it wait (see shape), or where that isn't
// possible, and for upload, by dropping what goes over it (nftables "limit"). A family profile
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

let fs = require('fs');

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

// The limits that count right now: [{ id, down, up, macs }], with "profile" for
// a family profile's.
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
		if (length(macs)) push(out, { id, down: p.speed.down, up: p.speed.up, macs: sort(keys(macs)), profile: true });
	}
	return out;
}

// Changes whenever other limits start or stop counting.
function key(devs, profs, norm_mac) {
	return join(' ', sort(map(active(devs, profs, norm_mac), (l) => l.id)));
}

// Download waits in a queue (tc: HTB with fq_codel) on the LAN side, so the
// sender notices and slows down. Only dropping what is over the limit lets
// some senders go on at nearly twice the speed: the device doesn't get it, but
// it fills the internet line all the same. Routers without tc still drop.
// HANDLE marks the queues as Doorman's.
const HANDLE = 'd0:';

// The tc commands, and each limited device's queue by the device's id. Those in
// a profile with a limit wait under the profile's queue and share it fairly.
function tree(act) {
	let out = [], marks = {}, num = 16;
	let add = (parent, rate, ceil, leaf) => {
		let id = sprintf('%s%x', HANDLE, num++);
		// What may pass at once: 20 ms worth, at least two full packets.
		let burst = max(int(ceil * 125 / 50), 3200);
		push(out, sprintf('class add dev %%s parent %s classid %s htb rate %dkbit ceil %dkbit burst %d cburst %d quantum 6000', parent, id, rate, ceil, burst, burst));
		// On a slow limit one packet alone takes longer than fq_codel's usual 5 ms.
		let target = max(5, int(18200 / ceil) + 1);
		if (leaf) push(out, sprintf('qdisc add dev %%s parent %s fq_codel limit 1024 target %dms interval %dms', id, target, 95 + target));
		return id;
	};
	let own = {};
	for (let d in filter(act, (l) => l.down && !l.profile)) own[d.id] = d.down;
	for (let p in filter(act, (l) => l.down && l.profile)) {
		// Each gets its share, and what the others leave: together never more than the limit.
		let share = max(8, int(p.down / length(p.macs))), top = add(HANDLE, p.down, p.down, false);
		for (let mac in p.macs) {
			let id = replace(mac, /:/g, ''), most = min(own[id] ?? p.down, p.down);
			marks[id] = add(top, min(share, most), most, true);
		}
	}
	for (let id, down in own) marks[id] ??= add(HANDLE, down, down, true);
	return { cmds: out, marks };
}

function queue_file() { return require('doorman.core').RUN + '/slow_tc'; }

// The main queue of a port, as tc shows it.
function root_of(dev) {
	let core = require('doorman.core');
	return match(core.sh('tc qdisc show dev ' + core.shq(dev) + ' 2>/dev/null'), /(^|\n)qdisc (\S+) (\S+) root/);
}

// Take the queues away again, also from a port that was the LAN before.
function unshape() {
	let core = require('doorman.core'), was = core.read_json(queue_file(), null);
	if (!was) return;
	if (was.ok && root_of(was.lan)?.[3] == HANDLE) system('tc qdisc del dev ' + core.shq(was.lan) + ' root 2>/dev/null');
	fs.unlink(queue_file());
}

// Set up the queues for these limits. Returns each device's queue, or null when
// this router can't (no tc, or another shaper such as SQM is on the LAN side).
function shape(act, lan) {
	let core = require('doorman.core'), t = tree(act), was = core.read_json(queue_file(), null);
	if (!length(t.marks)) { unshape(); return null; }
	let dev = core.shq(lan), cmds = map(t.cmds, (c) => sprintf(c, lan)), key = join('\n', cmds), root = root_of(lan);
	if (was?.ok && was.lan == lan && was.key == key && root?.[3] == HANDLE) return t.marks;
	if (was?.lan != lan) unshape();
	let ok = !!root && root[3] in ['0:', HANDLE];
	if (ok) {
		// Anything without a queue of its own goes straight on (default 0).
		let batch = core.RUN + '/slow.tc';
		fs.writefile(batch, key + '\n');
		ok = system('tc qdisc del dev ' + dev + ' root 2>/dev/null; tc qdisc add dev ' + dev + ' root handle ' + HANDLE + ' htb default 0 >/dev/null 2>&1') == 0 &&
			system('tc -b ' + core.shq(batch) + ' >/dev/null 2>&1') == 0;
		if (!ok && root_of(lan)?.[3] == HANDLE) system('tc qdisc del dev ' + dev + ' root 2>/dev/null');
		fs.unlink(batch);
	}
	core.write_json(queue_file(), { lan, key, ok, marks: t.marks });
	return ok ? t.marks : null;
}

// False when the queues are gone: the network was restarted, for example.
function intact() {
	let was = require('doorman.core').read_json(queue_file(), null);
	return !was?.ok || root_of(was.lan)?.[3] == HANDLE;
}

// Bytes that left each limited device's queue: what it really got.
function sent() {
	let core = require('doorman.core'), was = core.read_json(queue_file(), null), out = {}, by = {}, id = null;
	if (!was?.ok) return out;
	for (let k, c in was.marks) by[c] = join(':', map([0, 2, 4, 6, 8, 10], (i) => substr(k, i, 2)));
	for (let line in split(core.sh('tc -s class show dev ' + core.shq(was.lan) + ' 2>/dev/null'), '\n')) {
		let m = match(line, /^class htb (\S+) /);
		if (m) { id = m[1]; continue; }
		if (id && by[id] && (m = match(line, /^ *Sent ([0-9]+) bytes/))) out[by[id]] = +m[1];
	}
	return out;
}

// The rules, for Doorman's own table (devices.apply_rules). marks: the queues
// from shape(), or null to drop what is over the limit.
function rules(devs, profs, norm_mac, lan, marks) {
	let sets = '', chains = '', note = '', up = '', down = '';
	// The burst is what may pass at once: a fifth of a second's worth, and
	// never so little that a few full packets already go over it.
	let over = (kbit) => {
		let rate = int(kbit * 125);
		return sprintf('limit rate over %d bytes/second burst %d bytes counter drop comment "doorman: speed"', rate, max(int(rate / 5), 15000));
	};
	let take = (id, macs, what) => {
		let from = sprintf('\t\tiifname "%s" ether saddr { %s }', lan, join(', ', macs));
		sets += sprintf('\tset slow4_%s { type ipv4_addr; size 1024; flags dynamic,timeout; timeout 10m; }\n', id) +
			sprintf('\tset slow6_%s { type ipv6_addr; size 1024; flags dynamic,timeout; timeout 10m; }\n', id);
		note += sprintf('%s update @slow4_%s { ip saddr }\n%s update @slow6_%s { ip6 saddr }\n', from, id, from, id);
		down += sprintf('\t\toifname "%s" ip daddr @slow4_%s %s\n', lan, id, what) +
			sprintf('\t\toifname "%s" ip6 daddr @slow6_%s %s\n', lan, id, what);
	};
	for (let l in active(devs, profs, norm_mac)) {
		if (l.up) up += sprintf('\t\tiifname "%s" ether saddr { %s } %s\n', lan, join(', ', l.macs), over(l.up));
		if (!l.down || marks) continue;
		// One bucket for both address kinds, so it isn't twice the speed.
		chains += sprintf('\tchain slow_%s {\n\t\t%s\n\t}\n', l.id, over(l.down));
		take(l.id, l.macs, 'jump slow_' + l.id);
	}
	for (let id, queue in marks ?? {})
		take(id, [join(':', map([0, 2, 4, 6, 8, 10], (i) => substr(id, i, 2)))], 'meta priority set ' + queue);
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

return { read, save, remove, key, active, tree, shape, unshape, intact, sent, rules, offload_off };
