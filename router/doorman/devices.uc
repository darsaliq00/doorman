// Doorman devices: approval, pause and schedules, live speed, data use, Wake-on-LAN.
//
// Each device is a "device" section in /etc/config/doorman keyed by MAC:
//   state      approved | blocked | pending
//   name       friendly name set in the app
//   paused     1 = no internet right now (manual pause)
//   speed_down / speed_up  kbit/s; when they count: see slow.uc
//   presence   1 = tell the app when it comes home or leaves (presence.uc)
//   was        MACs it had before (move)
//   sched_from / sched_to  "HH:MM", sched_days "1234567" (1 = Monday):
//              no internet during that window
//
// Firewall rules live in our own nft tables (inet doorman, bridge doorman):
//   - unapproved MACs: counted, and dropped when protection is on
//   - paused MACs (manual or scheduled): no internet
//   - per-IP byte counters for live speed
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const SEEN = core.RUN + '/seen.json';
const NFT = core.RUN + '/rules.nft';
const SPEED = core.RUN + '/speed.json';
const PAUSED = core.RUN + '/paused';

function norm_mac(m) {
	m = lc(trim('' + (m ?? '')));
	return match(m, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s) ? m : null;
}

function sid(mac) { return 'm_' + replace(mac, /:/g, ''); }

// Last address and time per device live in RAM (written every few seconds);
// a copy on flash, written at most every 6 hours, brings the last known
// addresses back after a reboot.
const SEEN_KEEP = '/etc/doorman/seen.json';
const SEEN_KEEP_EVERY = 6 * 3600;

function load_seen() { return core.read_json(SEEN, null) ?? core.read_json(SEEN_KEEP, {}); }

function save_seen(s) {
	core.ensure_dir(core.RUN);
	core.write_json(SEEN, s);
	let st = fs.stat(SEEN_KEEP);
	if (!st || core.now() - st.mtime > SEEN_KEEP_EVERY) {
		core.ensure_dir('/etc/doorman');
		core.write_json(SEEN_KEEP, s);
	}
}

function as_list(v) { return type(v) == 'array' ? v : v ? [v] : []; }

function all() {
	let c = core.cursor(), out = [];
	c.foreach('doorman', 'device', (s) => {
		push(out, {
			mac: s.mac, name: s.name ?? '', hostname: s.hostname ?? '',
			state: s.state ?? 'pending', first_seen: +(s.first_seen ?? 0), added: s.added == '1',
			paused: s.paused == '1',
			schedule: s.sched_from ? { from: s.sched_from, to: s.sched_to, days: s.sched_days ?? '1234567' } : null,
			limit: +(s.limit_mb ?? 0) > 0 ? { mb: +s.limit_mb, action: s.limit_action ?? 'alert' } : null,
			day_limit: +(s.day_mb ?? 0) > 0 ? { mb: +s.day_mb, action: s.day_action ?? 'alert' } : null,
			speed: require('doorman.slow').read(s), presence: s.presence == '1',
			vpn: s.vpn ?? null, timeline: s.timeline == '1', profile: s.profile ?? null, bonus_until: +(s.bonus_until ?? 0),
			allow_until: +(s.allow_until ?? 0), only: s.only == '1', pause_until: s.paused == '1' ? +(s.pause_until ?? 0) : 0,
			blocks: { apps: s.block_app ?? [], sites: s.block_site ?? [] }, was: as_list(s.was), kind: s.kind ?? null,
		});
	});
	return out;
}

// Is a schedule window active right now? Windows may cross midnight.
function in_window(sch) {
	if (!sch?.from || !sch?.to) return false;
	let t = localtime();
	let mins = t.hour * 60 + t.min;
	let hm = (s) => { let p = split(s, ':'); return +p[0] * 60 + +p[1]; };
	let a = hm(sch.from), b = hm(sch.to);
	let wday = t.wday == 0 ? 7 : t.wday;          // 1 = Monday ... 7 = Sunday
	let yday = wday == 1 ? 7 : wday - 1;
	let days = sch.days ?? '1234567';
	if (a <= b)
		return index(days, '' + wday) >= 0 && mins >= a && mins < b;
	// crosses midnight: evening part belongs to today, morning part to yesterday's window
	return (index(days, '' + wday) >= 0 && mins >= a) || (index(days, '' + yday) >= 0 && mins < b);
}

// Paused by itself or with its family profile; bonus time lifts either.
function paused_now() {
	let profs = require('doorman.family').profiles(core.cursor()), now = core.now();
	return map(filter(all(), (d) => {
		let p = d.profile ? profs[d.profile] : null;
		if (d.bonus_until > now || p?.bonus_until > now) return false;
		return d.paused || in_window(d.schedule) || p?.paused || in_window(p?.schedule) || p?.over?.time;
	}), (d) => d.mac);
}

// Write a "no internet from-to" window into a device's or profile's section;
// null removes it. Returns an error, or null.
function set_schedule(c, sec, s) {
	let ok = (x) => match('' + x, /^([01][0-9]|2[0-3]):[0-5][0-9]$/s);
	if (!s) {
		for (let o in ['sched_from', 'sched_to', 'sched_days']) c.delete('doorman', sec, o);
		return null;
	}
	if (!ok(s.from) || !ok(s.to)) return 'times must be HH:MM';
	c.set('doorman', sec, 'sched_from', s.from);
	c.set('doorman', sec, 'sched_to', s.to);
	c.set('doorman', sec, 'sched_days', replace('' + (s.days ?? '1234567'), /[^1-7]/g, '') || '1234567');
	return null;
}

// Devices that use a VPN profile (vpn.uc): their packets get the profile's
// mark, which the routing rules send through the VPN, and their DNS goes to
// the VPN's DNS server, whichever one the device asks. The same for the DNS of
// whole networks that use one; their way out is in the routing rules.
function vpn_rules(devs, uniq) {
	let vpn = require('doorman.vpn'), sets = '', marks = '', dns = '', dns6 = '';
	for (let v in vpn.active(core.cursor())) {
		let macs = uniq(map(filter(devs, (d) => d.vpn == v.id), (d) => d.mac));
		if (!length(macs)) continue;
		sets += sprintf('\tset %s { type ether_addr; elements = { %s } }\n', v.id, join(', ', macs));
		marks += sprintf('\t\tether saddr @%s meta mark set meta mark & 0x%08x | 0x%08x\n', v.id, 0xffffffff ^ vpn.MASK, v.mark);
		if (!v.dns) continue;
		dns += sprintf('\t\tether saddr @%s meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 dnat ip to %s\n', v.id, v.dns);
		dns6 += sprintf('\t\tether saddr @%s meta nfproto ipv6 meta l4proto { tcp, udp } th dport 53 reject\n', v.id);
	}
	for (let v in vpn.net_dns(core.cursor())) {
		dns += sprintf('\t\tiifname "%s" meta nfproto ipv4 meta l4proto { tcp, udp } th dport 53 dnat ip to %s\n', v.dev, v.dns);
		dns6 += sprintf('\t\tiifname "%s" meta nfproto ipv6 meta l4proto { tcp, udp } th dport 53 reject\n', v.dev);
	}
	if (!length(sets) && !length(dns)) return '';
	// Answers to connections that came in from outside (port forwards,
	// Tailscale) go back the way they came, not through the VPN.
	let out = !length(sets) ? '' : sets + '\tchain vpn_mark {\n\t\ttype filter hook prerouting priority mangle + 5; policy accept;\n' +
		'\t\tct direction reply return\n\t\tip daddr 100.64.0.0/10 return\n' + marks + '\t}\n';
	if (length(dns)) out += '\tchain vpn_dns {\n\t\ttype nat hook prerouting priority dstnat - 5; policy accept;\n' + dns + '\t}\n' +
		'\tchain vpn_dns6 {\n\t\ttype filter hook input priority filter - 5; policy accept;\n' + dns6 + '\t}\n';
	return out;
}

// Rebuild both nft tables from the config.
function apply_rules() {
	let st = core.settings();
	let devs = all(), profs = require('doorman.family').profiles(core.cursor());
	let ok = map(filter(devs, (d) => d.state == 'approved'), (d) => d.mac);
	// Blocked devices are dropped whether protection is on or off (with it
	// off, the "not approved" rule only counts), over IPv4 and IPv6 alike.
	let bad = map(filter(devs, (d) => d.state == 'blocked'), (d) => d.mac);
	let pz = paused_now();
	// Only well-formed MACs, each once (a duplicate or odd one fails the whole load).
	let uniq = (l) => { let s = {}; for (let m in l) { m = norm_mac(m); if (m) s[m] = true; } return sort(keys(s)); };
	ok = uniq(ok); bad = uniq(bad); pz = uniq(pz);
	let only = require('doorman.only').rules(uniq(map(filter(devs, (d) => d.only && d.state == 'approved'), (d) => d.mac)), st.lan);
	let el = (l) => length(l) ? sprintf('elements = { %s }', join(', ', l)) : '';
	let verdict = st.enforce ? 'counter drop' : 'counter';
	let lan = st.lan;
	// The bridge the LAN is on (br-lan, also when the LAN is VLAN br-lan.1).
	// Only that bridge is filtered: other bridges (VoIP, IoT, guest) are not
	// Doorman's, and filtering them cut off their devices.
	let bridge = replace(lan, /\.[0-9]+$/, '');
	let slow = require('doorman.slow'), queues = slow.shape(slow.active(devs, profs, norm_mac), lan);
	let inet = `
table inet doorman {
	set approved { type ether_addr; ${el(ok)} }
	set blocked { type ether_addr; ${el(bad)} }
	set paused { type ether_addr; ${el(pz)} }
	set up4 { type ipv4_addr; size 1024; flags dynamic; counter; }
	set down4 { type ipv4_addr; size 1024; flags dynamic; counter; }
	set up6 { type ipv6_addr; size 1024; flags dynamic,timeout; timeout 10m; counter; }
	set down6 { type ipv6_addr; size 1024; flags dynamic,timeout; timeout 10m; counter; }
	chain check {
		type filter hook forward priority filter - 5; policy accept;
		iifname "${lan}" ether saddr @blocked counter drop comment "doorman: blocked"
		iifname "${lan}" ether saddr != @approved ${verdict} comment "doorman: not approved"
		iifname "${lan}" ether saddr @paused counter drop comment "doorman: paused"
	}
	chain acct {
		# After everything that drops: what was dropped never reached the device.
		type filter hook forward priority filter + 10; policy accept;
		iifname "${lan}" update @up4 { ip saddr }
		oifname "${lan}" update @down4 { ip daddr }
		iifname "${lan}" update @up6 { ip6 saddr }
		oifname "${lan}" update @down6 { ip6 daddr }
	}
${vpn_rules(devs, uniq)}${require('doorman.block').rules(devs, uniq, lan)}${require('doorman.family').ask_rules(lan)}${slow.rules(devs, profs, norm_mac, lan, queues)}${only.inet}}
`;
	let br = `
table bridge doorman {
	set approved { type ether_addr; ${el(ok)} }
	set blocked { type ether_addr; ${el(bad)} }
${only.set}	chain check {
		type filter hook forward priority filter - 5; policy accept;
		meta ibrname "${bridge}" ether saddr @blocked counter drop comment "doorman: blocked"
		meta ibrname "${bridge}" ether saddr != @approved ${verdict} comment "doorman: not approved"
${only.bridge}	}
}
`;
	core.ensure_dir(core.RUN);
	fs.writefile(PAUSED, join(' ', sort(pz)) + '|' + require('doorman.slow').key(devs, profs, norm_mac) + '|' + require('doorman.block').key(devs));
	// One transaction: the old tables go and the new ones come in together,
	// so if the new rules don't load, the old ones stay in place (before, the
	// old tables were deleted first and a failed load left no filtering).
	let load = (parts) => {
		let txt = '';
		for (let p in parts) txt += sprintf('table %s doorman {}\ndelete table %s doorman\n', p, p);
		txt += join('', map(parts, (p) => p == 'inet' ? inet : br));
		fs.writefile(NFT, txt);
		let out = core.sh('nft -f ' + NFT + ' 2>&1; echo "rc=$?"');
		return { ok: !!match(out, /rc=0\s*$/), msg: trim(replace(out, /rc=[0-9]+\s*$/, '')) };
	};
	let r = load(['inet', 'bridge']);
	if (r.ok) { fs.unlink(core.RUN + '/nft_error'); return true; }
	// Some firmware has no bridge filtering (kmod-nft-bridge missing): keep
	// the internet rules at least, and note why for the router check.
	let r2 = load(['inet']);
	fs.writefile(core.RUN + '/nft_error', r.msg);
	if (r2.ok) {
		system('nft delete table bridge doorman 2>/dev/null');
		return true;
	}
	fs.writefile(core.RUN + '/nft_error', r2.msg);
	return false;
}

// Why the last rule load failed (nft's own message), or null.
function rules_error() { return trim(fs.readfile(core.RUN + '/nft_error') ?? '') || null; }

function remove_rules() {
	system('nft delete table inet doorman 2>/dev/null; nft delete table bridge doorman 2>/dev/null');
	require('doorman.slow').unshape();
}

// Called every loop: re-apply only when other devices are paused or slowed
// down than before.
function refresh_pauses() {
	let devs = all(), pz = join(' ', sort(paused_now())) + '|' +
		require('doorman.slow').key(devs, require('doorman.family').profiles(core.cursor()), norm_mac) + '|' + require('doorman.block').key(devs);
	if (pz != trim(fs.readfile(PAUSED) ?? '') || !require('doorman.slow').intact()) {
		apply_rules();
		core.bump();
	}
}

// absent: known from a DHCP lease or fixed address, not seen on the network
// right now (so its last-seen time stays as it was).
function seen(mac, ip, host, approve_new, absent) {
	mac = norm_mac(mac);
	if (!mac) return null;
	let s = load_seen();
	s[mac] = { ip: ip || s[mac]?.ip || '', last: absent ? (s[mac]?.last ?? 0) : core.now(), host: host || s[mac]?.host || '' };
	save_seen(s);

	let c = core.cursor();
	if (c.get('doorman', sid(mac))) {
		if (host && !c.get('doorman', sid(mac), 'hostname')) {
			c.set('doorman', sid(mac), 'hostname', host);
			c.commit('doorman');
		}
		return 'known';
	}
	c.set('doorman', sid(mac), 'device');
	c.set('doorman', sid(mac), 'mac', mac);
	if (host) c.set('doorman', sid(mac), 'hostname', host);
	// Nobody is home to answer: blocked, and only in the morning's report.
	let away = !approve_new && c.get('doorman', 'holiday', 'on') == '1';
	c.set('doorman', sid(mac), 'state', approve_new ? 'approved' : away ? 'blocked' : 'pending');
	c.set('doorman', sid(mac), 'first_seen', '' + core.now());
	c.commit('doorman');
	if (away) {
		core.event('holiday_blocked', { mac, ip: ip ?? '', hostname: host ?? '' });
		apply_rules();
		return 'blocked';
	}
	if (!approve_new) core.event('new_device', { mac, ip: ip ?? '', hostname: host ?? '' });
	return approve_new ? 'approved' : 'pending';
}

// A neighbour that stopped answering stays "complete" in /proc/net/arp
// (state STALE) for hours, so a device that left looked online. Here a
// wired device counts as present when the kernel confirmed it in the last
// STALE_OK seconds (ip -s neigh), and a WiFi client while it is associated
// and was heard from in the last WIFI_IDLE_MS.
const STALE_OK = 300;
// Some wired devices say nothing for hours (a switch, a printer) and would
// look offline. So a neighbour that isn't on this router's WiFi and wasn't
// confirmed for this long is asked, with one small ARP question. No answer:
// its entry fails, and it isn't asked again.
const QUIET_ASK = 120;
const WIFI_IDLE_MS = 300000;

// The WiFi knows at once that a client left, but its neighbour entries stay
// for minutes. So when one is missing on every radio, the kernel is told to
// ask at its addresses again: entries that get no answer are gone 3 seconds
// later, and a device that moved to a mesh router or access point answers.
// If the next scan doesn't find it either, it's offline.
// Kept by the watch loop, which scans again and again:
let own_wifi = {};      // clients of this router's radios at the last scan
let missed = {};        // those that were first missing then

// Devices present now: LAN neighbours recently confirmed, plus WiFi clients.
function scan() {
	let lan = core.settings().lan, found = {}, names = {}, wifi = {}, left = {}, check = '';
	for (let line in split(core.sh("for i in $(iwinfo 2>/dev/null | grep -oE '^[a-z0-9.-]+-ap[0-9]+|^wlan[0-9-]+'); do iwinfo $i assoclist; done"), '\n')) {
		let m = match(line, /^([0-9A-Fa-f:]{17})\s.*\s([0-9]+) ms ago/);
		if (m) wifi[lc(m[1])] = min(+m[2], wifi[lc(m[1])] ?? +m[2]);
	}
	for (let mac in own_wifi) if (!(mac in wifi)) left[mac] = true;
	let neigh = core.parse_json(core.sh('ip -j -s neigh show dev ' + core.shq(lan) + ' 2>/dev/null'), null);
	if (type(neigh) == 'array') {
		for (let n in neigh) {
			if (!n.lladdr || !n.dst) continue;
			let st = n.state?.[0] ?? '', mac = lc(n.lladdr);
			if (left[mac] && st != 'PERMANENT') {
				check += sprintf('ip neigh change %s lladdr %s dev %s nud probe\n', core.shq(n.dst), mac, core.shq(lan));
				continue;
			}
			if (st == 'STALE' && !(mac in wifi) && index(n.dst, ':') < 0 && (n.confirmed ?? 0) > QUIET_ASK)
				check += sprintf('ip neigh change %s lladdr %s dev %s nud probe\n', core.shq(n.dst), mac, core.shq(lan));
			if (!(st in ['REACHABLE', 'DELAY', 'PROBE', 'PERMANENT'] || (st == 'STALE' && (n.confirmed ?? 1e9) <= STALE_OK)))
				continue;
			if (index(n.dst, ':') < 0) { found[mac] ??= {}; found[mac].ip = n.dst; continue; }
			// IPv6 too: a device that only talks IPv6 must still show up (to be
			// approved or blocked). Its global address is shown when it has no IPv4.
			found[mac] ??= { ip: '' };
			if (!match(n.dst, /^fe80:/i)) found[mac].ip6 = n.dst;
		}
	} else {
		// No JSON-capable "ip" (busybox only): the old way.
		for (let line in split(fs.readfile('/proc/net/arp') ?? '', '\n')) {
			let f = split(trim(line), /\s+/);
			if (length(f) >= 6 && f[5] == lan && f[2] == '0x2') found[lc(f[3])] = { ip: f[0] };
		}
	}
	for (let line in split(fs.readfile('/tmp/dhcp.leases') ?? '', '\n')) {
		let f = split(trim(line), ' ');
		if (length(f) >= 4) names[lc(f[1])] = { host: f[3] != '*' ? f[3] : '', ip: f[2] };
	}
	if (length(check)) system('{ ' + check + '} >/dev/null 2>&1');
	for (let mac, idle in wifi) if (idle <= WIFI_IDLE_MS) found[mac] ??= { ip: '' };
	let gone = filter(keys(missed), (m) => !found[m]);
	if (length(gone)) {
		let s = load_seen();
		for (let m in gone) if (s[m]) s[m].gone = true;
		save_seen(s);
	}
	own_wifi = wifi; missed = left;
	for (let m in keys(found)) {
		found[m].host = names[m]?.host ?? '';
		if (!found[m].ip) found[m].ip = names[m]?.ip ?? '';
	}
	return found;
}

// Clients of this router's WiFi at the last scan: how long each was silent, in ms.
function wifi_idle() { return own_wifi; }

// --- A device that comes back with another MAC ---
//
// Phones make up a ("private") MAC for each WiFi network, and some change it
// now and then: the same phone is then a new device. move() gives the new MAC
// all the old one had. The router's counters (nlbwmon, the history files) keep
// what they counted under the old MAC, so the device remembers its old MACs
// ("was"), and what was counted for them counts for the device.

function is_private(mac) { return !!match(mac, /^.[26ae]/); }

// Old MAC -> the MAC that has its settings now.
function moved() {
	let out = {};
	core.cursor().foreach('doorman', 'device', (s) => { for (let m in as_list(s.was)) if (s.mac) out[m] = s.mac; });
	return out;
}

// Names that say nothing about which phone it is.
const ANY_PHONE = /^(android([-_].*)?|wlan.*|esp[-_].*|espressif|iphone|ipad|galaxy|phone|unknown|localhost|\*)?$/s;

// The device a new one probably was before, or null. Only a hint: a person
// decides, because anyone can give a phone someone else's name.
function same_as(d, devs, old) {
	if (d.state != 'pending') return null;
	let could = (x) => x.mac != d.mac && x.state in ['approved', 'blocked'] && !x.online &&
		x.last_seen > 0 && x.last_seen <= d.first_seen + 300;
	// It had this MAC before: back to an earlier one.
	if (old[d.mac]) return filter(devs, (x) => x.mac == old[d.mac] && could(x))[0]?.mac ?? null;
	let name = lc(d.hostname);
	if (!is_private(d.mac) || match(name, ANY_PHONE)) return null;
	let same = filter(devs, (x) => x.mac != d.mac && lc(x.hostname) == name);
	// Another one with this name is here now: the name isn't one phone's.
	if (length(filter(same, (x) => x.online && x.state != 'pending'))) return null;
	same = filter(same, (x) => is_private(x.mac) && could(x));
	let names = {};
	for (let x in same) if (length(x.name)) names[x.name] = true;
	if (length(names) > 1) return null;
	return sort(same, (a, b) => b.last_seen - a.last_seen)[0]?.mac ?? null;
}

function list() {
	let s = load_seen(), t = core.now(), out = [];
	let hints = require('doorman.hints').all(), said = require('doorman.said').all();
	let pz = paused_now(), vpns = require('doorman.vpn').names(core.cursor()), profs = require('doorman.family').profiles(core.cursor());
	for (let d in all()) {
		let v = s[d.mac] ?? {};
		d.hints = hints[d.mac] ?? null;
		d.said = said[d.mac] ?? null;       // its own name, model, maker and kind (said.uc)
		d.ip = v.ip ?? '';
		d.last_seen = v.last ?? 0;
		d.online = v.last && !v.gone ? (t - v.last) < 90 : false;
		d.paused_now = d.mac in pz;
		d.vpn_name = d.vpn ? (vpns[d.vpn] ?? null) : null;
		d.profile_name = d.profile ? (profs[d.profile]?.name ?? null) : null;
		d.bonus_until = max(d.bonus_until, profs[d.profile ?? '']?.bonus_until ?? 0);
		if (d.bonus_until <= t) d.bonus_until = 0;
		if (!d.hostname && v.host) d.hostname = v.host;
		push(out, d);
	}
	let old = moved();
	for (let d in out) d.same_as = same_as(d, out, old);
	return out;
}

// --- WiFi block: blocked devices can't even join the WiFi ---
//
// hostapd bans a MAC for a while (it can't associate, and is kicked if it
// is connected). The watcher renews the bans every loop, so a device that is
// approved again can join within BAN_MS.
const BAN_MS = 120000;

function wifi_block_on() { return core.cursor().get('doorman', 'main', 'wifi_block') == '1'; }

function hostapd_objects() {
	return filter(split(trim(core.sh("ubus list 'hostapd.*' 2>/dev/null")), '\n'), (o) => match(o, /^hostapd\.[^.]+$/s) && !match(o, /\.phy[0-9]+$/));
}

function wifi_bans(macs) {
	if (!wifi_block_on()) return;
	macs ??= map(filter(all(), (d) => d.state == 'blocked'), (d) => d.mac);
	if (!length(macs)) return;
	let cmds = '';
	for (let o in hostapd_objects())
		for (let m in macs)
			cmds += sprintf("ubus call %s del_client '%J' >/dev/null 2>&1\n", o,
				{ addr: m, reason: 5, deauth: true, ban_time: BAN_MS });
	system(cmds);
}

function set_wifi_block(on) {
	let c = core.cursor();
	c.set('doorman', 'main', 'wifi_block', on ? '1' : '0');
	c.commit('doorman');
	core.bump();
	wifi_bans();
	return { ok: true };
}

// --- MAC filter: add devices by MAC before they ever connect ---

// "aa:bb:cc:dd:ee:ff", "AA-BB-CC-DD-EE-FF" or "aabbccddeeff" -> aa:bb:cc:dd:ee:ff
function parse_mac(x) {
	let h = replace(lc(trim('' + (x ?? ''))), /[^0-9a-f]/g, '');
	if (length(h) != 12) return null;
	return join(':', map([0, 2, 4, 6, 8, 10], (i) => substr(h, i, 2)));
}

// Approved or blocked by itself: an old MAC of another device no longer is one.
function on_its_own(c, mac) {
	c.foreach('doorman', 'device', (s) => {
		let was = as_list(s.was);
		if (!(mac in was)) return;
		was = filter(was, (m) => m != mac);
		if (length(was)) c.set('doorman', s['.name'], 'was', was);
		else c.delete('doorman', s['.name'], 'was');
	});
}

// Add (or change) a device by MAC: state approved | blocked, optional name.
function add(mac, name, state) {
	mac = parse_mac(mac);
	if (!mac) return { error: 'not a MAC address (like aa:bb:cc:dd:ee:ff)' };
	if (!(state in ['approved', 'blocked'])) return { error: 'state must be approved or blocked' };
	let c = core.cursor();
	if (!c.get('doorman', sid(mac))) {
		c.set('doorman', sid(mac), 'device');
		c.set('doorman', sid(mac), 'mac', mac);
		c.set('doorman', sid(mac), 'first_seen', '' + core.now());
		c.set('doorman', sid(mac), 'added', '1');
	}
	c.set('doorman', sid(mac), 'state', state);
	on_its_own(c, mac);
	let n = substr(replace(trim('' + (name ?? '')), /[[:cntrl:]]/g, ''), 0, 40);
	if (length(n)) c.set('doorman', sid(mac), 'name', n);
	c.commit('doorman');
	core.bump();
	apply_rules();
	if (state == 'blocked') wifi_bans([mac]);
	return { ok: true, mac };
}

// Many at once, one per line: "MAC [name]". Lines that aren't a MAC are skipped.
function add_bulk(text, state) {
	let done = 0, skipped = [];
	for (let line in split('' + (text ?? ''), /\r?\n/)) {
		line = trim(line);
		if (!length(line) || substr(line, 0, 1) == '#') continue;
		let m = match(line, /^([0-9A-Fa-f]{2}([-:.]?[0-9A-Fa-f]{2}){5})\s*(.*)$/s);
		let r = m ? add(m[1], m[3], state) : { error: 'bad' };
		if (r.error) push(skipped, substr(line, 0, 40)); else done++;
	}
	return { ok: true, added: done, skipped };
}

// hours: approved for so long only, then it waits again (expire).
// only: internet only, kept away from the other devices (only.uc).
function set_state(mac, state, hours, only) {
	mac = norm_mac(mac);
	if (!mac || !(state in ['approved', 'blocked', 'pending'])) return { error: 'bad mac or state' };
	let c = core.cursor();
	if (!c.get('doorman', sid(mac))) return { error: 'unknown device' };
	if (hours != null && (state != 'approved' || !match('' + hours, /^[0-9]{1,3}$/s) || +hours < 1)) return { error: 'give the hours, 1 to 999' };
	let why = only && state == 'approved' ? require('doorman.only').why() : null;
	if (why) return { error: why };
	c.set('doorman', sid(mac), 'state', state);
	if (hours != null) c.set('doorman', sid(mac), 'allow_until', '' + (core.now() + hours * 3600));
	else c.delete('doorman', sid(mac), 'allow_until');
	if (only && state == 'approved') c.set('doorman', sid(mac), 'only', '1');
	else c.delete('doorman', sid(mac), 'only');
	if (state != 'pending') on_its_own(c, mac);
	c.commit('doorman');
	core.event('device_' + state, { mac });
	let ok = apply_rules();
	if (state == 'blocked') wifi_bans([mac]);
	// wifi: false: devices on this WiFi could still reach each other (only.prepare).
	if (ok && only) return { ok: true, wifi: require('doorman.only').wifi_ready() };
	return ok ? { ok: true } : { error: 'firewall update failed: ' + (rules_error() ?? 'unknown error') };
}

// Close the open connections of these devices.
function cut(macs) {
	let s = load_seen();
	for (let m in macs) if (match(s[m]?.ip ?? '', /^[0-9.]+$/s)) system('conntrack -D -s ' + s[m].ip + ' >/dev/null 2>&1');
}

function set_fields(mac, f) {
	mac = norm_mac(mac);
	if (!mac) return { error: 'bad mac' };
	let c = core.cursor();
	if (!c.get('doorman', sid(mac))) return { error: 'unknown device' };
	if ('name' in f) {
		let n = substr(replace(trim('' + f.name), /[[:cntrl:]]/g, ''), 0, 40);
		if (length(n)) c.set('doorman', sid(mac), 'name', n);
		else c.delete('doorman', sid(mac), 'name');
	}
	if ('paused' in f) {
		// minutes: paused for so long only (expire).
		if (f.minutes != null && (!f.paused || !match('' + f.minutes, /^[0-9]{1,4}$/s) || +f.minutes < 1)) return { error: 'give the minutes, 1 to 9999' };
		c.set('doorman', sid(mac), 'paused', f.paused ? '1' : '0');
		if (f.minutes != null) c.set('doorman', sid(mac), 'pause_until', '' + (core.now() + f.minutes * 60));
		else c.delete('doorman', sid(mac), 'pause_until');
		c.delete('doorman', sid(mac), 'bonus_until');      // a pause counts from now on
	}
	// A family profile's id, or null for none; blocked sites: { apps, sites }.
	if ('profile' in f) {
		if (f.profile && !require('doorman.family').exists(c, f.profile)) return { error: 'no such profile' };
		if (f.profile) c.set('doorman', sid(mac), 'profile', f.profile);
		else c.delete('doorman', sid(mac), 'profile');
	}
	if ('blocks' in f) {
		let e = require('doorman.block').save(c, sid(mac), f.blocks);
		if (e) return { error: e };
	}
	if ('schedule' in f) {
		let e = set_schedule(c, sid(mac), f.schedule);
		if (e) return { error: e };
	}
	// Monthly data limit: { mb, action: "alert" | "pause" }, or null to remove.
	// Daily data limit: { mb, action }, or null to remove. Resets at midnight.
	if ('day_limit' in f) {
		let l = f.day_limit;
		let mb = l ? int(l.mb ?? 0) : 0;
		if (mb > 0 && mb <= 1000000) {
			c.set('doorman', sid(mac), 'day_mb', '' + mb);
			c.set('doorman', sid(mac), 'day_action', l.action == 'pause' ? 'pause' : 'alert');
		} else {
			c.delete('doorman', sid(mac), 'day_mb');
			c.delete('doorman', sid(mac), 'day_action');
		}
	}
	if ('limit' in f) {
		let l = f.limit;
		let mb = l ? int(l.mb ?? 0) : 0;
		if (mb > 0 && mb <= 10000000) {
			c.set('doorman', sid(mac), 'limit_mb', '' + mb);
			c.set('doorman', sid(mac), 'limit_action', l.action == 'pause' ? 'pause' : 'alert');
		} else {
			c.delete('doorman', sid(mac), 'limit_mb');
			c.delete('doorman', sid(mac), 'limit_action');
		}
	}
	// Speed limit: { down, up, on } in kbit/s, or null to remove (slow.uc).
	if ('speed' in f) {
		let e = require('doorman.slow').save(c, sid(mac), f.speed);
		if (e) return { error: e };
	}
	// What kind of device it is, or null to let the app work it out.
	if ('kind' in f) {
		if (f.kind && !(f.kind in require('doorman.hints').KINDS)) return { error: 'no such kind of device' };
		if (f.kind) c.set('doorman', sid(mac), 'kind', f.kind);
		else c.delete('doorman', sid(mac), 'kind');
	}
	// Tell when it comes home or leaves (presence.uc).
	if ('presence' in f) {
		if (f.presence) c.set('doorman', sid(mac), 'presence', '1');
		else c.delete('doorman', sid(mac), 'presence');
	}
	if ('only' in f) {
		if (f.only && c.get('doorman', sid(mac), 'state') != 'approved') return { error: 'approve the device first' };
		let why = f.only ? require('doorman.only').why() : null;
		if (why) return { error: why };
		if (f.only) c.set('doorman', sid(mac), 'only', '1');
		else c.delete('doorman', sid(mac), 'only');
	}
	// A VPN profile's id, or null for the normal internet.
	if ('vpn' in f) {
		if (f.vpn && !require('doorman.vpn').exists(c, f.vpn)) return { error: 'no such VPN profile' };
		if (f.vpn) c.set('doorman', sid(mac), 'vpn', f.vpn);
		else c.delete('doorman', sid(mac), 'vpn');
	}
	c.commit('doorman');
	core.bump();
	if ('blocks' in f || 'profile' in f) require('doorman.block').apply();
	let applied = apply_rules();
	// A limit this firewall can't load must not stay in the settings: it would
	// keep every later change (a pause, a block) from loading too.
	if (!applied && f.speed) {
		let why = rules_error() ?? 'unknown error';
		require('doorman.slow').remove(c, sid(mac));
		c.commit('doorman');
		apply_rules();
		return { error: 'this router\'s firewall can\'t limit speed: ' + why };
	}
	if (!applied && ('vpn' in f || 'blocks' in f || 'only' in f)) return { error: 'the firewall didn\'t take the change: ' + (rules_error() ?? 'unknown error') };
	// Open connections keep their old way out: close them, so the device
	// opens new ones through the VPN (or without it), and not to a blocked site.
	if ('vpn' in f || 'blocks' in f || 'profile' in f || f.only) cut([mac]);
	if (f.only) return { ok: true, wifi: require('doorman.only').wifi_ready() };
	return { ok: true };
}

// Called by the watcher: devices that were approved for a while wait again,
// and those that were paused for a while go on.
function expire() {
	for (let d in all()) {
		if (d.pause_until && core.now() >= d.pause_until) set_fields(d.mac, { paused: false });
		if (!d.allow_until || d.state != 'approved' || core.now() < d.allow_until) continue;
		if (set_state(d.mac, 'pending').error) continue;
		cut([d.mac]);
		core.event('temp_over', { mac: d.mac, name: d.name, hostname: d.hostname });
	}
}

function forget(mac) {
	mac = norm_mac(mac);
	if (!mac) return { error: 'bad mac' };
	let c = core.cursor();
	if (!c.get('doorman', sid(mac))) return { error: 'unknown device' };
	let was = as_list(c.get('doorman', sid(mac), 'was'));
	c.delete('doorman', sid(mac));
	c.commit('doorman');
	for (let m in [mac, ...was]) { require('doorman.sites').forget(m); require('doorman.screen').forget(m); }
	core.bump();
	apply_rules();
	return { ok: true };
}

// The device with the MAC "from" has the MAC "to" now: its settings, fixed
// address and what it used so far go along, and the old entry is gone. The
// activity log can undo it.
function move(from, to) {
	from = norm_mac(from); to = norm_mac(to);
	if (!from || !to || from == to) return { error: 'bad mac' };
	let c = core.cursor(), old = c.get_all('doorman', sid(from)), now = c.get_all('doorman', sid(to));
	if (!old || !now) return { error: 'unknown device' };
	if (!(old.state in ['approved', 'blocked'])) return { error: 'the old device was never approved or blocked, so there is nothing to move' };
	let v = load_seen()[from];
	if (v?.last && !v.gone && core.now() - v.last < 90)
		return { error: 'both are on the network right now, so they aren\'t the same device. If it just changed its MAC, try again in two minutes' };
	c.delete('doorman', sid(to));
	c.set('doorman', sid(to), 'device');
	for (let k, x in old) if (substr(k, 0, 1) != '.' && !(k in ['mac', 'was'])) c.set('doorman', sid(to), k, x);
	c.set('doorman', sid(to), 'mac', to);
	if (now.hostname) c.set('doorman', sid(to), 'hostname', now.hostname);
	if (!old.name && now.name) c.set('doorman', sid(to), 'name', now.name);
	let was = {};
	for (let m in [...as_list(old.was), ...as_list(now.was), from]) if (m != to) was[m] = true;
	c.set('doorman', sid(to), 'was', slice(keys(was), -20));
	c.delete('doorman', sid(from));
	// Game mode has its own list of devices.
	let gamers = map(as_list(c.get('doorman', 'game', 'mac')), lc);
	if (from in gamers) c.set('doorman', 'game', 'mac', uniq(map(gamers, (m) => m == from ? to : m)));
	c.commit('doorman');
	require('doorman.limits').move(from, to);
	let fixed = require('doorman.lan').fixed_move(from, to);
	core.bump();
	require('doorman.block').apply();
	let applied = apply_rules();
	if (old.state == 'blocked') wifi_bans([to]);
	cut([to]);                 // open connections follow the new rules too
	if (from in gamers) require('doorman.game').refresh();
	if (!applied) return { error: 'firewall update failed: ' + (rules_error() ?? 'unknown error') };
	return { ok: true, state: old.state, fixed_address: fixed.ip ?? null, fixed_error: fixed.error ?? null };
}

function set_enforce(on) {
	if (on && require('doorman.mode').status().mode == 'switch') return { error: 'a switch lets everything through: turn protection on at the main router' };
	let c = core.cursor();
	c.set('doorman', 'main', 'enforce', on ? '1' : '0');
	c.commit('doorman');
	core.event('protection', { on });
	return apply_rules() ? { ok: true } : { error: 'firewall update failed: ' + (rules_error() ?? 'unknown error') };
}

// With flow offloading on, established connections skip the firewall, so
// the nft counters miss most traffic (all of it with hardware offload).
// Conntrack still counts offloaded connections: sum them per device instead.
function offloading() {
	let on = false;
	core.cursor().foreach('firewall', 'defaults', (s) => { if (s.flow_offloading == '1') on = true; });
	return on;
}

function conntrack_bytes() {
	if (trim(fs.readfile('/proc/sys/net/netfilter/nf_conntrack_acct') ?? '1') == '0') {
		fs.writefile('/proc/sys/net/netfilter/nf_conntrack_acct', '1');
		fs.writefile('/etc/sysctl.d/90-doorman.conf', 'net.netfilter.nf_conntrack_acct=1\n');
	}
	let up = {}, down = {};
	// Per LAN address: bytes it sent (original direction) and received (reply).
	// (An update must not go on with the script of the version before: new name.)
	let awk = core.RUN + '/ct46.awk';
	if (!fs.stat(awk)) {
		core.ensure_dir(core.RUN);
		fs.writefile(awk, join('\n', [
			'/^ipv[46]/ { s = ""; ob = ""; rb = ""',
			'  for (i = 1; i <= NF; i++) {',
			'    if (s == "" && $i ~ /^src=/) s = substr($i, 5)',
			'    else if ($i ~ /^bytes=/) { if (ob == "") ob = substr($i, 7); else if (rb == "") rb = substr($i, 7) }',
			'  }',
			'  if (s ~ /^(10|192[.]168|172[.](1[6-9]|2[0-9]|3[01]))[.]|:/ && ob != "") { u[s] += ob; d[s] += rb }',
			'}',
			'END { for (k in u) printf "%s %.0f %.0f\\n", k, u[k], d[k] }', '']));
	}
	for (let line in split(core.sh('awk -f ' + awk + ' /proc/net/nf_conntrack 2>/dev/null'), '\n')) {
		let f = split(line, ' ');
		// IPv6 is written out in full there: 2001:0db8:0000:...
		if (index(f[0], ':') >= 0) f[0] = arrtoip(iptoarr(f[0]) ?? []) ?? '';
		if (length(f) == 3) { up[f[0]] = +f[1]; down[f[0]] = +f[2]; }
	}
	return { up, down };
}

// Live speed per device: byte counters now vs the previous call.
function speed() {
	let t = core.mono(), prev = core.read_json(SPEED, null);
	// Two screens or phones asking at nearly the same time: too short to
	// measure, so the second one gets what the first one got.
	if (prev?.bps && t - prev.t < 1) return { interval: prev.interval, bps: prev.bps };
	let read = (set) => {
		let out = {};
		// While the rules are being rebuilt the set may be missing; nft then
		// prints an error instead of JSON.
		let j = {};
		try { j = json(core.sh('nft -j list set inet doorman ' + set + ' 2>/dev/null')) ?? {}; } catch (e) {}
		for (let o in j.nftables ?? [])
			for (let e in o.set?.elem ?? [])
				if (e.elem?.val) out[e.elem.val] = e.elem.counter?.bytes ?? 0;
		return out;
	};
	let off = offloading();
	let ct = off ? conntrack_bytes() : null;
	let cur = off ? { t, up: ct.up, down: ct.down, src: 'conntrack' }
	              : { t, up: { ...read('up4'), ...read('up6') }, down: { ...read('down4'), ...read('down6') }, src: 'nft' };
	cur.sent = require('doorman.slow').sent();
	if (prev && prev.src != cur.src) prev = null;      // switched counting method: start over
	let ipmac = {};
	for (let line in split(fs.readfile('/proc/net/arp') ?? '', '\n')) {
		let f = split(trim(line), /\s+/);
		if (length(f) >= 4 && f[2] == '0x2') ipmac[f[0]] = lc(f[3]);
	}
	for (let line in split(core.sh('ip -6 neigh show dev ' + core.shq(core.settings().lan) + ' 2>/dev/null'), '\n')) {
		let m = match(line, /^([0-9a-f:]+) .*lladdr ([0-9a-f:]{17})/);
		if (m) ipmac[m[1]] = m[2];
	}
	let dt = prev ? cur.t - prev.t : 0;
	let res = {};
	if (dt > 0.5 && dt < 120) {
		// A device has several IPv6 addresses: add them up.
		for (let ip in keys({ ...cur.down, ...cur.up })) {
			if (!ipmac[ip]) continue;
			let r = res[ipmac[ip]] ??= { down: 0, up: 0 };
			for (let way in ['down', 'up']) {
				let bytes = (cur[way][ip] ?? 0) - (prev[way][ip] ?? cur[way][ip] ?? 0);
				if (bytes > 0) r[way] += int(bytes * 8 / dt);
			}
		}
		// Held back by a speed limit: what left its queue, not what came in for it.
		for (let mac, n in cur.sent) {
			if (!res[mac]) continue;
			let was = prev.sent?.[mac] ?? n;
			res[mac].down = int((n >= was ? n - was : n) * 8 / dt);
		}
	}
	core.write_json(SPEED, { ...cur, interval: dt, bps: res });
	return { interval: dt, bps: res };
}

// Data used per device (from nlbwmon, if installed), in bytes.
function usage(raw) {
	if (!fs.stat('/usr/sbin/nlbw')) return { available: false, small: core.small() };
	let j = core.parse_json(core.sh('nlbw -c json -g mac'), {});
	let out = {}, counted = {}, old = moved();
	let cols = j.columns ?? [];
	let im = index(cols, 'mac'), ir = index(cols, 'rx_bytes'), it = index(cols, 'tx_bytes');
	for (let row in j.data ?? []) {
		if (im < 0) continue;
		let mac = lc(row[im]), down = row[ir] ?? 0, up = row[it] ?? 0;
		counted[mac] = { down, up };
		let b = out[old[mac] ?? mac] ??= { down: 0, up: 0 };
		b.down += down; b.up += up;
	}
	let r = { available: true, period: 'current nlbwmon period', bytes: out };
	return raw ? { ...r, counted, moved: old } : r;
}

function wake(mac) {
	mac = norm_mac(mac);
	if (!mac) return { error: 'bad mac' };
	let lan = core.settings().lan;
	if (fs.stat('/usr/bin/etherwake')) system(sprintf('etherwake -b -i %s %s', lan, mac));
	else if (fs.stat('/usr/bin/wakeonlan')) system('wakeonlan ' + mac);
	else return { error: 'install etherwake', install: 'etherwake' };
	core.event('wake', { mac });
	return { ok: true };
}

return {
	add, add_bulk, wifi_bans, set_wifi_block, wifi_block_on, rules_error,
	norm_mac, cut, in_window, set_schedule, all, list, scan, seen, set_state, set_fields, forget, move, moved, set_enforce,
	load_seen, wifi_idle, offloading, apply_rules, expire, remove_rules, refresh_pauses, speed, usage, wake,
};
