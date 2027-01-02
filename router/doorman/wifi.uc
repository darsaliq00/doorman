// Doorman WiFi: networks, radios, connected clients, guest network.
// Changes go through core.apply(), so a bad change undoes itself unless the
// app confirms it.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const GUEST_NET = 'guest';
const GUEST_ZONE = 'guest';

function ubus_json(path, method, args) {
	let out = trim(core.sh(sprintf('ubus call %s %s %s', path, method, core.shq(sprintf('%J', args ?? {})))));
	return match(out, /^[[{]/) ? core.parse_json(out, null) : null;
}

// section name -> live interface name (e.g. default_radio0 -> phy0-ap0)
function ifnames() {
	let st = ubus_json('network.wireless', 'status') ?? {}, out = {};
	for (let radio in keys(st))
		for (let i in st[radio].interfaces ?? [])
			if (i.section) out[i.section] = i.ifname;
	return out;
}

function clients(ifname) {
	let a = ubus_json('iwinfo', 'assoclist', { device: ifname });
	return map(a?.results ?? [], (c) => ({
		mac: lc(c.mac), signal: c.signal, rx_rate: c.rx?.rate, tx_rate: c.tx?.rate, inactive: c.inactive,
	}));
}

function radios() {
	let c = core.cursor(), out = [];
	let st = ubus_json('network.wireless', 'status') ?? {};
	c.foreach('wireless', 'wifi-device', (s) => {
		let live = st[s['.name']] ?? {};
		let iface = live.interfaces?.[0]?.ifname;
		let info = iface ? ubus_json('iwinfo', 'info', { device: iface }) : null;
		push(out, {
			id: s['.name'], band: s.band ?? (s.hwmode == '11a' ? '5g' : '2g'),
			channel: s.channel ?? 'auto', live_channel: info?.channel,
			htmode: s.htmode ?? '', txpower: s.txpower ?? '', country: s.country ?? '',
			enabled: s.disabled != '1', up: live.up ?? false,
		});
	});
	return out;
}

// key is only returned when reveal = true (for the QR code / show password).
function networks(reveal) {
	let c = core.cursor(), names = ifnames(), out = [], off = {};
	c.foreach('wireless', 'wifi-device', (r) => { if (r.disabled == '1') off[r['.name']] = true; });
	c.foreach('wireless', 'wifi-iface', (s) => {
		if ((s.mode ?? 'ap') != 'ap') return;
		let ifn = names[s['.name']];
		push(out, {
			id: s['.name'], ssid: s.ssid ?? '', radio: s.device, network: s.network ?? '',
			encryption: s.encryption ?? 'none', key: reveal ? (s.key ?? '') : null,
			// On a radio that is off, a network is off too. The guest WiFi has a switch of its own.
			hidden: s.hidden == '1', enabled: s.disabled != '1' && (!off[s.device] || (s.network ?? '') == GUEST_NET), isolate: s.isolate == '1',
			guest: (s.network ?? '') == GUEST_NET, ifname: ifn ?? '',
			clients: ifn ? clients(ifn) : [],
		});
	});
	return out;
}

// One line each: hostapd reads its settings line by line.
function valid_ssid(x) { return length(x) >= 1 && length(x) <= 32 && !match(x, /[[:cntrl:]]/); }
function valid_key(x) { return length(x) >= 8 && length(x) <= 63 && !match(x, /[[:cntrl:]]/); }

const RELOAD = ['wifi reload'];

// A radio that isn't running (off, or stopped by "wifi down") is started:
// "wifi reload" leaves one alone that was stopped.
function start_cmd(radio) {
	if (!match(radio ?? '', /^[A-Za-z0-9_]+$/s) || (ubus_json('network.wireless', 'status') ?? {})[radio]?.up) return RELOAD;
	return ['wifi up ' + radio];
}

function set_radio(id, f) {
	return core.apply(['wireless'], f.enabled ? start_cmd(id) : RELOAD, (c) => {
		if (c.get('wireless', id) != 'wifi-device') return { error: 'unknown radio' };
		if (('channel' in f || 'htmode' in f || 'enabled' in f) && require('doorman.mesh').uses_radio(c, id))
			return { error: 'your mesh routers are connected through this radio, and this change would cut them off' };
		if ('channel' in f) {
			let ch = '' + f.channel;
			if (ch != 'auto' && !match(ch, /^[0-9]{1,3}$/s)) return { error: 'bad channel' };
			c.set('wireless', id, 'channel', ch);
			c.delete('wireless', id, 'dm_channel');     // the one to go back to after internet over WiFi
		}
		if ('htmode' in f) {
			if (!match('' + f.htmode, /^(HT|VHT|HE|EHT)(20|40|80|160|320)$/s)) return { error: 'bad width' };
			c.set('wireless', id, 'htmode', f.htmode);
			c.delete('wireless', id, 'dm_htmode');
		}
		if ('txpower' in f) {
			if (f.txpower === '' || f.txpower == null) c.delete('wireless', id, 'txpower');
			else c.set('wireless', id, 'txpower', '' + int(f.txpower));
		}
		if ('enabled' in f) c.set('wireless', id, 'disabled', f.enabled ? '0' : '1');
	});
}

function restart() {
	system('wifi reload >/dev/null 2>&1 &');
	core.event('wifi_restart', {});
	return { ok: true };
}

// --- Guest WiFi: own bridge + subnet, internet only, clients isolated ---

function guest_zone(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => {
		if (!z && (GUEST_NET in (type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ')))) z = s.name;
	});
	return z ?? GUEST_ZONE;
}

function guest_status(reveal) {
	let c = core.cursor();
	let ifaces = filter(networks(reveal), (n) => n.guest);
	return {
		exists: !!c.get('network', GUEST_NET),
		enabled: length(ifaces) > 0 && length(filter(ifaces, (n) => n.enabled)) > 0,
		subnet: c.get('network', GUEST_NET, 'ipaddr') ?? '',
		networks: ifaces,
		off_at: +(c.get('doorman', 'guest', 'off_at') ?? 0),
		rotate: c.get('doorman', 'guest', 'rotate') ?? '', rotate_at: +(c.get('doorman', 'guest', 'rotate_at') ?? 0),
	};
}

// Pick a 192.168.x.1 not used by any other interface.
function free_subnet(c) {
	let used = {};
	c.foreach('network', 'interface', (s) => {
		let m = match(s.ipaddr ?? '', /^192\.168\.([0-9]+)\./);
		if (m) used[m[1]] = true;
	});
	for (let x in [50, 60, 70, 80, 90, 150, 250]) if (!used['' + x]) return x;
	return 51;
}

function guest_setup(f) {
	return core.apply(['network', 'dhcp', 'firewall', 'wireless'],
		['/etc/init.d/network reload', '/etc/init.d/dnsmasq reload', '/etc/init.d/firewall reload', 'wifi reload'], (c) => {
		if (!c.get('network', GUEST_NET)) {
			let x = free_subnet(c);
			c.set('network', 'guest_br', 'device');
			c.set('network', 'guest_br', 'type', 'bridge');
			c.set('network', 'guest_br', 'name', 'br-guest');
			c.set('network', 'guest_br', 'bridge_empty', '1');
			c.set('network', GUEST_NET, 'interface');
			c.set('network', GUEST_NET, 'proto', 'static');
			c.set('network', GUEST_NET, 'device', 'br-guest');
			c.set('network', GUEST_NET, 'ipaddr', `192.168.${x}.1`);
			c.set('network', GUEST_NET, 'netmask', '255.255.255.0');

			c.set('dhcp', GUEST_NET, 'dhcp');
			c.set('dhcp', GUEST_NET, 'interface', GUEST_NET);
			c.set('dhcp', GUEST_NET, 'start', '100');
			c.set('dhcp', GUEST_NET, 'limit', '150');
			c.set('dhcp', GUEST_NET, 'leasetime', '2h');

			c.set('firewall', 'guest_zone', 'zone');
			c.set('firewall', 'guest_zone', 'name', GUEST_ZONE);
			c.set('firewall', 'guest_zone', 'network', [GUEST_NET]);
			c.set('firewall', 'guest_zone', 'input', 'REJECT');
			c.set('firewall', 'guest_zone', 'output', 'ACCEPT');
			c.set('firewall', 'guest_zone', 'forward', 'REJECT');
			c.set('firewall', 'guest_fwd', 'forwarding');
			c.set('firewall', 'guest_fwd', 'src', GUEST_ZONE);
			c.set('firewall', 'guest_fwd', 'dest', 'wan');
			c.set('firewall', 'guest_dhcp', 'rule');
			c.set('firewall', 'guest_dhcp', 'name', 'Guest-DHCP-DNS');
			c.set('firewall', 'guest_dhcp', 'src', GUEST_ZONE);
			c.set('firewall', 'guest_dhcp', 'proto', 'tcp udp');
			c.set('firewall', 'guest_dhcp', 'dest_port', '53 67 68');
			c.set('firewall', 'guest_dhcp', 'target', 'ACCEPT');
		}

		// One guest network per enabled radio, same name and password.
		let ssid = f.ssid ?? c.get('doorman', 'guest', 'ssid') ?? 'Guest';
		let key = f.key ?? c.get('doorman', 'guest', 'key') ?? trim(core.sh("head -c 6 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'"));
		if (!valid_ssid(ssid) || !valid_key(key)) return { error: 'guest name 1-32 and password 8-63 characters' };
		let enabled = f.enabled ?? true;
		c.foreach('wireless', 'wifi-device', (r) => {
			let id = 'guest_' + r['.name'];
			c.set('wireless', id, 'wifi-iface');
			c.set('wireless', id, 'device', r['.name']);
			c.set('wireless', id, 'mode', 'ap');
			c.set('wireless', id, 'network', GUEST_NET);
			c.set('wireless', id, 'ssid', ssid);
			c.set('wireless', id, 'encryption', 'sae-mixed');
			c.set('wireless', id, 'key', key);
			c.set('wireless', id, 'isolate', '1');
			c.set('wireless', id, 'disabled', enabled ? '0' : '1');
		});

		c.set('doorman', 'guest', 'guest');
		c.set('doorman', 'guest', 'ssid', ssid);
		c.set('doorman', 'guest', 'key', key);
		let hours = +(f.hours ?? 0);
		if (enabled && hours > 0) c.set('doorman', 'guest', 'off_at', '' + (core.now() + hours * 3600));
		else c.delete('doorman', 'guest', 'off_at');
		require('doorman.wifikeys').fit(c);
		c.commit('doorman');
	});
}

// hours: on for so long only (guest_timer).
function guest_enable(on, hours) {
	return core.apply(['wireless'], RELOAD, (c) => {
		let n = 0;
		c.foreach('wireless', 'wifi-iface', (s) => {
			if (s.network == GUEST_NET) { c.set('wireless', s['.name'], 'disabled', on ? '0' : '1'); n++; }
		});
		if (!n) return { error: 'guest network not set up' };
		if (on && hours > 0) { c.set('doorman', 'guest', 'guest'); c.set('doorman', 'guest', 'off_at', '' + (core.now() + hours * 3600)); c.commit('doorman'); }
		else if (!on) { c.delete('doorman', 'guest', 'off_at'); c.commit('doorman'); }
	});
}

// Called by the watcher: turn guest WiFi off when its timer runs out.
function guest_timer() {
	let at = +(core.cursor().get('doorman', 'guest', 'off_at') ?? 0);
	if (at && core.now() >= at) {
		let c = core.cursor();
		c.foreach('wireless', 'wifi-iface', (s) => {
			if (s.network == GUEST_NET) c.set('wireless', s['.name'], 'disabled', '1');
		});
		c.commit('wireless');
		c.delete('doorman', 'guest', 'off_at');
		c.commit('doorman');
		system('wifi reload >/dev/null 2>&1');
		core.event('guest_off', { reason: 'timer' });
	}
}

// --- A new guest password by itself, every week or month ---

// Easy to read out and type: no 0/o, 1/l/i.
function new_key() {
	const CHARS = 'abcdefghjkmnpqrstuvwxyz23456789';
	let out = '';
	for (let line in split(trim(core.sh("head -c 40 /dev/urandom | hexdump -v -e '1/1 \"%u\\n\"'")), '\n'))
		if (length(out) < 10 && +line < 248) out += substr(CHARS, +line % 31, 1);     // 248 = 8 * 31: every letter as likely
	return length(out) == 10 ? out : null;
}

// The next change: at 4 in the morning, in 7 days, or on the 1st of the month.
function next_rotate(every, now) {
	let l = localtime(now);
	if (every == 'month') return timelocal({ year: l.mon == 12 ? l.year + 1 : l.year, mon: l.mon == 12 ? 1 : l.mon + 1, mday: 1, hour: 4, min: 0, sec: 0 });
	let t = localtime(now + 7 * 86400);
	return timelocal({ year: t.year, mon: t.mon, mday: t.mday, hour: 4, min: 0, sec: 0 });
}

function guest_rotate_now() {
	let c = core.cursor(), key = new_key(), n = 0;
	if (!key) return { error: 'could not make a password' };
	c.foreach('wireless', 'wifi-iface', (s) => {
		if (s.network != GUEST_NET || (s.encryption ?? 'none') == 'none') return;
		c.set('wireless', s['.name'], 'key', key); n++;
	});
	if (!n) return { error: 'guest network not set up, or it has no password' };
	c.commit('wireless');
	if (c.get('doorman', 'guest')) c.set('doorman', 'guest', 'key', key);
	let every = c.get('doorman', 'guest', 'rotate');
	if (every) c.set('doorman', 'guest', 'rotate_at', '' + next_rotate(every, core.now()));
	c.commit('doorman');
	system('(sleep 1; wifi reload) >/dev/null 2>&1 </dev/null &');
	return { ok: true };
}

// every: "week", "month" or "" for never.
function guest_rotate(every) {
	if (!(every in ['week', 'month', ''])) return { error: 'every must be week, month or empty' };
	let c = core.cursor();
	if (!c.get('network', GUEST_NET)) return { error: 'set up guest WiFi first' };
	c.set('doorman', 'guest', 'guest');
	if (every) {
		c.set('doorman', 'guest', 'rotate', every);
		c.set('doorman', 'guest', 'rotate_at', '' + next_rotate(every, core.now()));
	} else { c.delete('doorman', 'guest', 'rotate'); c.delete('doorman', 'guest', 'rotate_at'); }
	c.commit('doorman');
	return { ok: true };
}

// Called by the watcher every loop. The event says that it changed, never
// the password: viewers can read events.
function rotate_timer() {
	let c = core.cursor(), at = +(c.get('doorman', 'guest', 'rotate_at') ?? 0);
	if (!at || core.now() < at || !c.get('doorman', 'guest', 'rotate')) return;
	let r = guest_rotate_now();
	if (r.ok) core.event('guest_password', {});
	else {
		c.set('doorman', 'guest', 'rotate_at', '' + next_rotate(c.get('doorman', 'guest', 'rotate'), core.now()));
		c.commit('doorman');
	}
}

// --- One WiFi name for 2.4 and 5 GHz (band steering) ---
//
// The main network of every radio gets the same name and password, 802.11k/v
// is turned on so the router can suggest a band to a device, and usteer moves
// devices: to 5 GHz while they are near (strong signal), back to 2.4 GHz when
// they go far and 5 GHz gets weak. Turning it off gives the networks their
// old names back.

const USTEER_SVC = "sh -c '[ \"$(uci -q get doorman.steer.on)\" = 1 ] && { /etc/init.d/usteer enable; /etc/init.d/usteer restart; } || { /etc/init.d/usteer stop; /etc/init.d/usteer disable; }'";

const STEER_CHECK = '/tmp/doorman/steer_check.json';
function have_usteer() { return !!fs.stat('/usr/sbin/usteerd') || !!fs.stat('/sbin/usteerd'); }

// The first non-guest access point of each radio.
function main_ifaces(c) {
	let out = {}, bands = {};
	c.foreach('wireless', 'wifi-device', (r) => { bands[r['.name']] = r.band ?? (r.hwmode == '11a' ? '5g' : '2g'); });
	c.foreach('wireless', 'wifi-iface', (s) => {
		if ((s.mode ?? 'ap') != 'ap' || s.network == GUEST_NET || out[s.device]) return;
		out[s.device] = { id: s['.name'], radio: s.device, band: bands[s.device] ?? '', ssid: s.ssid ?? '',
			key: s.key ?? '', encryption: s.encryption ?? 'none', enabled: s.disabled != '1',
			kv: s.ieee80211k == '1' && s.bss_transition == '1' };
	});
	return sort(values(out), (a, b) => a.band < b.band ? -1 : a.band > b.band ? 1 : 0);
}

// Is this network one of those that share their name for both bands?
function steered(c, id) {
	if (c.get('doorman', 'steer', 'on') != '1') return false;
	let on = filter(main_ifaces(c), (x) => x.enabled);
	return length(on) > 1 && length(filter(on, (x) => x.id == id)) > 0 && length(filter(on, (x) => x.ssid == on[0].ssid)) == length(on);
}

function set_network(id, f) {
	let steer = ('ssid' in f || 'key' in f) && steered(core.cursor(), id);
	let radio = core.cursor().get('wireless', id, 'device');
	let run = f.enabled ? start_cmd(radio) : RELOAD;
	return core.apply(steer ? ['wireless', 'usteer', 'doorman'] : ['wireless', 'doorman'], steer ? [...run, USTEER_SVC] : run, (c) => {
		if (c.get('wireless', id) != 'wifi-iface') return { error: 'unknown network' };
		if ('ssid' in f && !valid_ssid(f.ssid)) return { error: 'name must be 1-32 characters' };
		if ('key' in f && !valid_key(f.key)) return { error: 'password must be 8-63 characters' };
		// With one name for both bands, both change: otherwise they'd be two networks again.
		for (let x in steer ? map(filter(main_ifaces(c), (m) => m.enabled), (m) => m.id) : [id]) {
			if ('ssid' in f) c.set('wireless', x, 'ssid', f.ssid);
			if ('key' in f) {
				c.set('wireless', x, 'key', f.key);
				if ((c.get('wireless', x, 'encryption') ?? 'none') == 'none') c.set('wireless', x, 'encryption', 'sae-mixed');
			}
		}
		if (steer && 'ssid' in f) c.foreach('usteer', 'usteer', (s) => c.set('usteer', s['.name'], 'ssid_list', [f.ssid]));
		require('doorman.wifikeys').fit(c);
		if ('hidden' in f) c.set('wireless', id, 'hidden', f.hidden ? '1' : '0');
		if ('enabled' in f) c.set('wireless', id, 'disabled', f.enabled ? '0' : '1');
		// Its radio is off: that has to go on too. The other networks on it were
		// off with it and stay off, so that no forgotten one comes back.
		if (f.enabled && radio && c.get('wireless', radio, 'disabled') == '1') {
			c.set('wireless', radio, 'disabled', '0');
			let others = [];
			c.foreach('wireless', 'wifi-iface', (s) => {
				if (s.device == radio && s['.name'] != id && (s.mode ?? 'ap') == 'ap' && s.network != GUEST_NET && s.disabled != '1') push(others, s['.name']);
			});
			for (let x in others) c.set('wireless', x, 'disabled', '1');
		}
	});
}

function steer_status() {
	let c = core.cursor();
	let m = main_ifaces(c), on = filter(m, (x) => x.enabled);
	let same = length(on) > 1 && length(filter(on, (x) => x.ssid == on[0].ssid && x.key == on[0].key && x.encryption == on[0].encryption)) == length(on);
	let installed = have_usteer();
	let names = ifnames();
	return {
		on: c.get('doorman', 'steer', 'on') == '1' && same, same, usteer: installed,
		running: installed && system('pidof usteerd >/dev/null 2>&1') == 0,
		kv: length(on) > 0 && length(filter(on, (x) => x.kv)) == length(on),
		networks: map(m, (x) => ({ id: x.id, radio: x.radio, band: x.band, ssid: x.ssid, enabled: x.enabled,
			clients: names[x.id] ? length(clients(names[x.id])) : 0 })),
		check: core.read_json(STEER_CHECK, null),
	};
}

// Every radio that's switched on is up (WiFi came back after a change).
function radios_up() {
	let st = ubus_json('network.wireless', 'status') ?? {}, any = false;
	let hostapd = system('ubus list hostapd >/dev/null 2>&1') == 0;
	for (let r, v in st) {
		if (v.disabled || v.config?.disabled) continue;
		any = true;
		if (!v.up) return false;
		// netifd says "up" even when hostapd refused the config (e.g. an
		// option this hostapd build doesn't know): then the AP has no
		// hostapd object, or it isn't ENABLED. DFS = radar check, still fine.
		if (!hostapd) continue;
		for (let i in v.interfaces ?? []) {
			if (i.config?.mode != 'ap' || i.config?.disabled) continue;
			if (!i.ifname) return false;
			let h = ubus_json('hostapd.' + i.ifname, 'get_status');
			if (!(h?.status in ['ENABLED', 'DFS'])) return false;
		}
	}
	return any;
}

// Does this hostapd build know 802.11v (bss_transition)? Builds without
// WNM reject the option and then no WiFi comes up at all.
function have_wnm() {
	let bin = trim(core.sh('readlink -f /usr/sbin/hostapd 2>/dev/null'));
	return !length(bin) || system(sprintf('grep -q bss_transition %s 2>/dev/null', core.shq(bin))) == 0;
}
function wait_radios_up(secs) {
	for (let i = 0; i < secs / 2; i++) { if (radios_up()) return true; system('sleep 2'); }
	return radios_up();
}

function steer_apply(f) {
	if (!have_usteer()) return { error: 'usteer is not installed', need: 'usteer' };
	f ??= {};
	return core.apply(['wireless', 'usteer', 'doorman'], ['wifi reload', USTEER_SVC], (c) => {
		let m = filter(main_ifaces(c), (x) => x.enabled);
		if (length(m) < 2) return { error: 'needs a WiFi network on two radios (2.4 and 5 GHz)' };
		let base = m[0];
		let ssid = f.ssid ?? base.ssid, key = f.key ?? base.key;
		let enc = base.encryption == 'none' && f.key ? 'sae-mixed' : base.encryption;
		if (!valid_ssid(ssid)) return { error: 'name must be 1-32 characters' };
		if (enc != 'none' && !valid_key(key)) return { error: 'password must be 8-63 characters' };
		// Old names, for turning it off again.
		if (c.get('doorman', 'steer', 'on') != '1') {
			c.set('doorman', 'steer', 'steer');
			c.set('doorman', 'steer', 'prev', sprintf('%J', map(m, (x) => ({ id: x.id, ssid: x.ssid, key: x.key, encryption: x.encryption }))));
		}
		c.set('doorman', 'steer', 'on', '1');
		let kv = have_wnm();
		for (let x in m) {
			c.set('wireless', x.id, 'ssid', ssid);
			c.set('wireless', x.id, 'encryption', enc);
			if (enc != 'none') c.set('wireless', x.id, 'key', key);
			if (kv) {
				c.set('wireless', x.id, 'ieee80211k', '1');
				c.set('wireless', x.id, 'bss_transition', '1');
			}
		}
		let u = null;
		c.foreach('usteer', 'usteer', (s) => { u ??= s['.name']; });
		if (!u) u = c.add('usteer', 'usteer');
		c.set('usteer', u, 'network', 'lan');
		c.set('usteer', u, 'ssid_list', [ssid]);
		c.set('usteer', u, 'band_steering_interval', '60000');   // near: try 5 GHz every minute
		c.set('usteer', u, 'band_steering_min_snr', '-60');      // "near" = stronger than -60 dBm
		c.set('usteer', u, 'roam_scan_snr', '-75');              // far: ask the device to look around
		c.set('usteer', u, 'roam_trigger_snr', '-80');           // very far: move it
		require('doorman.wifikeys').fit(c);
	});
}

// f: { ssid, key } (default: the 2.4 GHz network's name and password)
//
// Some WiFi drivers/hostapd builds refuse 802.11k/v (ieee80211k,
// bss_transition), and then no WiFi comes up at all. So after the change
// the radios are checked: if they don't come up, the same names are kept
// without 802.11k/v; if even that fails, everything is put back.
//
// The check can take close to a minute, longer than the web server lets a
// request run, so it runs in the background (`doorman steer-check`) and the
// app reads the outcome from steer_status().check. The check confirms or
// undoes the change itself; the usual 90 s auto-undo stays as a backstop.

function steer_enable(f) {
	let r = steer_apply(f);
	if (r.error) return r;
	core.write_json(STEER_CHECK, { state: 'checking', at: time() });
	system('(/usr/bin/doorman steer-check) >/dev/null 2>&1 </dev/null &');
	return { ok: true, checking: true };
}

function steer_check() {
	let done = (v) => { core.write_json(STEER_CHECK, { ...v, at: time() }); return v; };
	system('sleep 3');
	if (wait_radios_up(20)) {
		core.confirm();
		if (have_wnm()) return done({ state: 'ok', kv: true });
		return done({ state: 'ok', kv: false, note: "This router's WiFi doesn't support 802.11k/v, so it was left off; one name works, with less steering." });
	}
	let c = core.cursor();
	c.foreach('wireless', 'wifi-iface', (s) => {
		c.delete('wireless', s['.name'], 'ieee80211k');
		c.delete('wireless', s['.name'], 'bss_transition');
	});
	c.commit('wireless');
	system('wifi reload >/dev/null 2>&1');
	system('sleep 3');
	if (wait_radios_up(20)) {
		core.confirm();
		core.event('wifi_steer', { kv: false });
		return done({ state: 'ok', kv: false, note: "This router's WiFi doesn't support 802.11k/v, so it was left off; one name works, with less steering." });
	}
	core.revert();
	return done({ state: 'failed', error: "The WiFi didn't come back up with one name on this router, so the change was undone. Send diagnostics (Router page) so we can see why." });
}

function steer_disable() {
	let cfgs = have_usteer() ? ['wireless', 'usteer', 'doorman'] : ['wireless', 'doorman'];
	return core.apply(cfgs, have_usteer() ? ['wifi reload', USTEER_SVC] : ['wifi reload'], (c) => {
		let prev = core.parse_json(c.get('doorman', 'steer', 'prev') ?? '[]', []);
		for (let p in prev) {
			if (c.get('wireless', p.id) != 'wifi-iface') continue;
			c.set('wireless', p.id, 'ssid', p.ssid);
			c.set('wireless', p.id, 'encryption', p.encryption);
			if (length(p.key)) c.set('wireless', p.id, 'key', p.key);
		}
		c.foreach('wireless', 'wifi-iface', (s) => {
			c.delete('wireless', s['.name'], 'ieee80211k');
			c.delete('wireless', s['.name'], 'bss_transition');
		});
		c.set('doorman', 'steer', 'steer');
		c.set('doorman', 'steer', 'on', '0');
		c.delete('doorman', 'steer', 'prev');
		require('doorman.wifikeys').fit(c);
	});
}

return { ifnames, radios_up, have_wnm, new_key, main_ifaces, wait_radios_up, valid_ssid, valid_key, USTEER_SVC, radios, networks, set_network, set_radio, restart, guest_zone, guest_status, guest_setup, guest_enable, guest_timer, guest_rotate, guest_rotate_now, rotate_timer,
	steer_status, steer_enable, steer_disable, steer_check };
