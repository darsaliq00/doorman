// Doorman WiFi uplink: the router gets its internet from another WiFi
// network (a neighbour's or a phone's hotspot, a main router without a
// cable run), like a travel router. One radio joins that network as a
// client (interface "wwan", in the internet zone); your own WiFi, LAN and
// DHCP stay as they are. The client and your WiFi on that radio share the
// upstream network's channel.
// Changes go through core.apply() (undone after 90 s unless confirmed).
//
// OpenWrt keeps your own WiFi on that radio off the air for as long as the
// client searches for its network: a phone's hotspot that went away took the
// home WiFi with it. So the watcher parks the client (switched off, marked
// dm_parked) when it finds nothing, and lets it try again once the internet
// is needed and the network can be heard.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const IFACE = 'wwan';
const STA = 'dm_uplink';
const PARK_AFTER = 30;       // seconds of searching before your own WiFi goes first
const LOOK = 60, LOOK_MAX = 900;     // while parked and without internet: how often to listen for it

function ubus_json(path, method, args) {
	let out = trim(core.sh(sprintf('ubus call %s %s %s', path, method, core.shq(sprintf('%J', args ?? {})))));
	return match(out, /^[[{]/) ? core.parse_json(out, null) : null;
}

function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split('' + v, /[ ,]+/); }

// OpenWrt "encryption" for a network found by a scan.
function enc_of(e) {
	if (!e?.enabled) return 'none';
	let wpa = e.wpa ?? [], auth = e.authentication ?? [];
	let sae = 'sae' in auth, psk = 'psk' in auth;
	if (sae && psk) return 'sae-mixed';
	if (sae) return 'sae';
	if (1 in wpa && 2 in wpa) return 'psk-mixed';
	if (psk) return 'psk2';
	return null;     // enterprise (802.1X) or WEP: not offered
}

// A live interface of each radio, to scan through.
function radio_ifaces() {
	let st = ubus_json('network.wireless', 'status') ?? {}, out = {};
	for (let r, v in st) {
		let i = v.interfaces?.[0]?.ifname;
		if (i) out[r] = { ifname: i, band: v.config?.band ?? '' };
	}
	return out;
}

// Networks this router can see, strongest first, per radio.
function scan(only) {
	let out = [];
	for (let radio, ri in radio_ifaces()) {
		if (only && radio != only) continue;
		let r = ubus_json('iwinfo', 'scan', { device: ri.ifname }) ?? {};
		for (let n in r.results ?? []) {
			if (!length(n.ssid ?? '')) continue;
			push(out, { radio, band: ri.band, ssid: n.ssid, bssid: n.bssid, channel: n.channel, signal: n.signal,
				encryption: enc_of(n.encryption) });
		}
	}
	sort(out, (a, b) => (b.signal ?? -200) - (a.signal ?? -200));
	// One entry per name and radio (the strongest access point).
	let seen = {}, res = [];
	for (let n in out) { let k = n.radio + '|' + n.ssid; if (!seen[k]) { seen[k] = true; push(res, n); } }
	return { networks: res };
}

function status() {
	let c = core.cursor();
	let on = c.get('wireless', STA) == 'wifi-iface';
	let live = ubus_json('network.interface.' + IFACE, 'status');
	return {
		on,
		ssid: on ? c.get('wireless', STA, 'ssid') : null,
		radio: on ? c.get('wireless', STA, 'device') : null,
		up: !!live?.up,
		// Out of reach (or a wrong password), or it uses the addresses of the home network.
		parked: on && c.get('wireless', STA, 'disabled') == '1' ? (c.get('wireless', STA, 'dm_parked') ?? null) : null,
		address: live?.['ipv4-address']?.[0]?.address ?? '',
		gateway: (filter(live?.route ?? [], (r) => r.target == '0.0.0.0')[0])?.nexthop ?? '',
	};
}

function wan_zone(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (!z && ('wan' in as_list(s.network))) z = s; });
	return z;
}

// Give the radio its own channel back.
function own_channel(c, radio) {
	let ch = radio ? c.get('wireless', radio, 'dm_channel') : null;
	if (ch != null) { c.set('wireless', radio, 'channel', ch); c.delete('wireless', radio, 'dm_channel'); }
}

// The client only works on the other network's channel. The radio's own one is
// remembered, for when the client is off.
function their_channel(c, radio, channel) {
	if (!(+channel > 0)) return;
	if (c.get('wireless', radio, 'dm_channel') == null)
		c.set('wireless', radio, 'dm_channel', c.get('wireless', radio, 'channel') ?? 'auto');
	c.set('wireless', radio, 'channel', '' + int(channel));
}

// f: { radio, ssid, bssid?, channel, encryption, key, backup }. backup: make it
// the backup connection in the same step, so WiFi and internet are
// interrupted once and there is one change to confirm.
function connect(f) {
	f ??= {};
	let c0 = core.cursor();
	if (c0.get('doorman', 'main', 'mode') == 'ap' && c0.get('network', 'wan', 'disabled') == '1')
		return { error: 'This router is in access point mode. Internet over WiFi works only in router mode: switch back to router mode first.' };
	let ssid = '' + (f.ssid ?? '');
	if (!length(ssid) || length(ssid) > 32) return { error: 'pick a network' };
	let enc = f.encryption ?? 'psk2';
	if (!(enc in ['none', 'psk2', 'psk-mixed', 'sae', 'sae-mixed'])) return { error: 'this kind of WiFi security isn\'t supported here' };
	if (enc != 'none' && (length('' + (f.key ?? '')) < 8 || length('' + f.key) > 63)) return { error: 'the password must be 8-63 characters' };
	let failover = require('doorman.failover');
	failover.heal_later();
	let r = core.apply(['network', 'wireless', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload'], (c) => {
		if (c.get('wireless', f.radio) != 'wifi-device') return { error: 'no such radio' };
		let before = c.get('wireless', STA, 'device') ?? '';
		c.set('network', IFACE, 'interface');
		c.set('network', IFACE, 'proto', 'dhcp');
		c.set('network', IFACE, 'metric', '20');     // a wired WAN, when there is one, wins
		c.set('wireless', STA, 'wifi-iface');
		c.set('wireless', STA, 'device', f.radio);
		c.set('wireless', STA, 'mode', 'sta');
		c.set('wireless', STA, 'network', IFACE);
		c.set('wireless', STA, 'ssid', ssid);
		c.set('wireless', STA, 'encryption', enc);
		if (enc != 'none') c.set('wireless', STA, 'key', '' + f.key); else c.delete('wireless', STA, 'key');
		if (match('' + (f.bssid ?? ''), /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/) && f.lock) c.set('wireless', STA, 'bssid', f.bssid);
		else c.delete('wireless', STA, 'bssid');
		c.delete('wireless', STA, 'disabled');
		c.delete('wireless', STA, 'dm_parked');
		if (length(before) && before != f.radio) own_channel(c, before);
		their_channel(c, f.radio, f.channel);
		let z = wan_zone(c);
		if (!z) return { error: 'no internet (wan) firewall zone' };
		let nets = as_list(z.network);
		if (!(IFACE in nets)) c.set('firewall', z['.name'], 'network', [...nets, IFACE]);
		if (f.backup) return failover.change(c, { on: true, wifi: true });
	});
	// The app then knows that this router did both.
	return f.backup && r?.ok ? { ...r, backup: true } : r;
}

function disconnect() {
	return core.apply(['network', 'wireless', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload'], (c) => {
		if (c.get('wireless', STA) != 'wifi-iface') return { error: 'no WiFi uplink is set up' };
		let radio = c.get('wireless', STA, 'device');
		own_channel(c, radio);
		c.delete('wireless', STA);
		c.delete('network', IFACE);
		let z = wan_zone(c);
		if (z) c.set('firewall', z['.name'], 'network', filter(as_list(z.network), (n) => n != IFACE));
	});
}

// --- The watcher's side ---

function sta_ifname() {
	for (let r, v in ubus_json('network.wireless', 'status') ?? {})
		for (let i in v.interfaces ?? []) if (i.section == STA) return i.ifname ?? null;
	return null;
}

function linked(ifname) { return !!ifname && trim(fs.readfile('/sys/class/net/' + ifname + '/carrier') ?? '') == '1'; }

// Is there a WiFi of your own on this radio that searching keeps off?
function own_wifi(c, radio) {
	let found = false;
	c.foreach('wireless', 'wifi-iface', (s) => {
		if (s['.name'] != STA && s.device == radio && s.mode == 'ap' && s.disabled != '1') found = true;
	});
	return found;
}

function ip_num(s) { let p = map(split('' + s, '.'), (x) => +x); return p[0] * 16777216 + p[1] * 65536 + p[2] * 256 + p[3]; }

// The other network hands out the same addresses as the home network (both
// 192.168.1.x): the router can't tell them apart, so nothing gets through.
function same_network() {
	let a = ubus_json('network.interface.' + IFACE, 'status')?.['ipv4-address']?.[0];
	if (!a) return false;
	for (let b in ubus_json('network.interface.lan', 'status')?.['ipv4-address'] ?? []) {
		let size = 2 ** (32 - min(a.mask, b.mask));
		if (int(ip_num(a.address) / size) == int(ip_num(b.address) / size)) return true;
	}
	return false;
}

function reload(text) {
	system('logger -t doorman ' + core.shq(text));
	system('wifi reload >/dev/null 2>&1');
}

function park(c, why) {
	own_channel(c, c.get('wireless', STA, 'device'));
	c.set('wireless', STA, 'disabled', '1');
	c.set('wireless', STA, 'dm_parked', why);
	c.commit('wireless');
	reload(why == 'same' ? 'WiFi uplink parked: it uses the same addresses as the home network'
		: 'WiFi uplink parked: its network does not answer, and your own WiFi on that radio comes first');
}

// Does the main connection need help?
function needed(c) {
	if (c.get('network', 'wan') != 'interface' || c.get('network', 'wan', 'disabled') == '1') return true;
	if (!ubus_json('network.interface.wan', 'status')?.up) return true;
	return c.get('doorman', 'failover', 'on') == '1' && core.read_json(core.RUN + '/failover.json', {}).main_ok === false;
}

let searching = null, looked = null, tries = 0;

function tick() {
	let c = core.cursor();
	if (c.get('wireless', STA) != 'wifi-iface') { searching = null; return; }
	let radio = c.get('wireless', STA, 'device'), why = c.get('wireless', STA, 'dm_parked'), t = core.mono();
	if (c.get('wireless', STA, 'disabled') != '1') {
		looked = t;
		if (linked(sta_ifname())) {
			searching = null; tries = 0;
			if (same_network()) park(c, 'same');
			return;
		}
		if (!own_wifi(c, radio)) { searching = null; return; }
		searching ??= t;
		if (t - searching < PARK_AFTER) return;
		searching = null;
		tries++;
		return park(c, 'range');
	}
	searching = null;
	// Switched off by someone, or no use trying. A change that waits for the
	// app comes first.
	if (why != 'range' || core.pending_change()) return;
	// Listening disturbs your own WiFi for a moment: only when it is needed.
	if (!needed(c)) { tries = 0; return; }
	if (looked != null && t - looked < min(LOOK_MAX, LOOK * (1 << min(tries, 4)))) return;
	looked = t;
	let ssid = c.get('wireless', STA, 'ssid'), n = filter(scan(radio).networks, (x) => x.ssid == ssid)[0];
	if (!n) return;
	their_channel(c, radio, n.channel);
	c.delete('wireless', STA, 'disabled');
	c.delete('wireless', STA, 'dm_parked');
	c.commit('wireless');
	reload('WiFi uplink tries again: its network is back in reach');
}

return { scan, status, connect, disconnect, enc_of, tick };
