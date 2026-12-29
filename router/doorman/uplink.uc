// Doorman WiFi uplink: the router gets its internet from another WiFi
// network (a neighbour's or a phone's hotspot, a main router without a
// cable run), like a travel router. One radio joins that network as a
// client (interface "wwan", in the internet zone); your own WiFi, LAN and
// DHCP stay as they are. The client and your WiFi on that radio share the
// upstream network's channel.
// Changes go through core.apply() (undone after 90 s unless confirmed). The
// phone that asked for it may be the last one back on WiFi, so the watcher
// confirms too, once the client is connected and your own WiFi is on.
//
// OpenWrt keeps your own WiFi on that radio off the air for as long as the
// client searches for its network: a phone's hotspot that went away took the
// home WiFi with it. So the watcher parks the client (switched off, marked
// dm_parked) when it finds nothing, and lets it try again once the internet
// is needed and the network can be heard.
//
// Sharing a channel also means that your own WiFi has to work there. A radio
// set to 160 MHz can't on 149-177, because 177 is forbidden nearly
// everywhere: the client connected, and the home WiFi stayed off. So the
// radio gets a width that fits while the client is on.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const IFACE = 'wwan';
const STA = 'dm_uplink';
const MINE = core.RUN + '/uplink-change';    // the change that joined or left a network
const PARK_AFTER = 30;       // seconds of searching before your own WiFi goes first
const OWN_AFTER = 20;        // seconds your own WiFi may stay off after the client connected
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

// Give the radio its own channel and width back.
function own_channel(c, radio) {
	if (!radio) return;
	for (let x in ['channel', 'htmode']) {
		let v = c.get('wireless', radio, 'dm_' + x);
		if (v != null) { c.set('wireless', radio, x, v); c.delete('wireless', radio, 'dm_' + x); }
	}
}

// Make the radio narrower, and remember its own width. True if it was wider.
function narrow(c, radio, most) {
	let own = c.get('wireless', radio, 'htmode') ?? '', m = match(own, /^(HT|VHT|HE|EHT)([0-9]+)[+-]?$/s);
	if (!m || +m[2] <= most) return false;
	if (c.get('wireless', radio, 'dm_htmode') == null) c.set('wireless', radio, 'dm_htmode', own);
	c.set('wireless', radio, 'htmode', m[1] + most);
	return true;
}

// The widest your own WiFi can be on a 5 GHz channel. 160 MHz only exists on
// 36-64 and 100-128, and there it means a minute of listening for radar
// first. 80 MHz from 165 on would reach 177.
function widest(channel) { return channel >= 165 ? 20 : 80; }

// The client only works on the other network's channel. The radio's own one is
// remembered, for when the client is off.
function their_channel(c, radio, channel) {
	if (!(+channel > 0)) return;
	if (c.get('wireless', radio, 'dm_channel') == null)
		c.set('wireless', radio, 'dm_channel', c.get('wireless', radio, 'channel') ?? 'auto');
	c.set('wireless', radio, 'channel', '' + int(channel));
	// Another network than before: start from the radio's own width.
	let own = c.get('wireless', radio, 'dm_htmode');
	if (own != null) { c.set('wireless', radio, 'htmode', own); c.delete('wireless', radio, 'dm_htmode'); }
	if ((c.get('wireless', radio, 'band') ?? '5g') == '5g' && +channel > 14) narrow(c, radio, widest(+channel));
}

// f: { radio, ssid, bssid?, channel, encryption, key, backup }. backup: make it
// the backup connection in the same step, so WiFi and internet are
// interrupted once and there is one change to confirm.
function connect(f) {
	f ??= {};
	let c0 = core.cursor();
	if (require('doorman.mode').status().mode == 'ap')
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
		if (match('' + (f.bssid ?? ''), /^([0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}$/s) && f.lock) c.set('wireless', STA, 'bssid', f.bssid);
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
	}, null, true);
	if (r?.ok) fs.writefile(MINE, core.pending_id());
	// The app then knows that this router did both.
	return f.backup && r?.ok ? { ...r, backup: true } : r;
}

// Forget the other network, inside somebody's core.apply().
function leave(c) {
	own_channel(c, c.get('wireless', STA, 'device'));
	c.delete('wireless', STA);
	c.delete('network', IFACE);
	let z = wan_zone(c);
	if (z) c.set('firewall', z['.name'], 'network', filter(as_list(z.network), (n) => n != IFACE));
}

// A change that leaves the other network. The watcher may confirm it.
function apply_leave(change) {
	let radio = core.cursor().get('wireless', STA, 'device') ?? '';
	let r = core.apply(['network', 'wireless', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload'], change, null, true);
	if (r?.ok) fs.writefile(MINE, 'off ' + core.pending_id() + ' ' + radio);
	return r;
}

function disconnect() {
	return apply_leave((c) => {
		if (c.get('wireless', STA) != 'wifi-iface') return { error: 'no WiFi uplink is set up' };
		// Without it there is no backup connection any more.
		let failover = require('doorman.failover');
		if (failover.uses_wifi(c)) return failover.change(c, { on: false });
		leave(c);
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

// Is your own WiFi on this radio off the air, though it is switched on?
function own_off(c, radio) {
	if (!own_wifi(c, radio)) return false;
	for (let i in ubus_json('network.wireless', 'status')?.[radio]?.interfaces ?? [])
		if (i.section != STA && i.config?.mode == 'ap' && linked(i.ifname)) return false;
	return true;
}

// How long it may take: on some channels it has to listen for radar first.
function own_wait(ch) { return ch >= 116 && ch <= 128 ? 630 : ch >= 52 && ch <= 144 ? 90 : OWN_AFTER; }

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
		: why == 'channel' ? 'WiFi uplink parked: your own WiFi does not work on the channel of its network'
		: 'WiFi uplink parked: its network does not answer, and your own WiFi on that radio comes first');
}

// Does the main connection need help?
function needed(c) {
	if (c.get('network', 'wan') != 'interface' || c.get('network', 'wan', 'disabled') == '1') return true;
	if (!ubus_json('network.interface.wan', 'status')?.up) return true;
	return c.get('doorman', 'failover', 'on') == '1' && core.read_json(core.RUN + '/failover.json', {}).main_ok === false;
}

// Joined, with an address, and your own WiFi is on: nothing to undo. Seen
// twice, so that it isn't just a moment.
let fine = 0;
function confirm_own() {
	let id = core.pending_id();
	if (!length(id) || id != trim(fs.readfile(MINE) ?? '')) { fine = 0; return; }
	if (!ubus_json('network.interface.' + IFACE, 'status')?.['ipv4-address']?.[0]) { fine = 0; return; }
	if (++fine < 2) return;
	fine = 0;
	fs.unlink(MINE);
	core.confirm();
}

// The other network is gone from the settings: fine once your own WiFi is back
// and the main connection is up. The phone that asked for it may have been
// on the other network itself. Without a main connection the app decides.
function confirm_left(c) {
	let id = core.pending_id(), m = split(trim(fs.readfile(MINE) ?? ''), ' ');
	if (!length(id) || m[0] != 'off' || m[1] != id) { fine = 0; return; }
	let w = ubus_json('network.interface.wan', 'status');
	if (!w?.up || !w['ipv4-address']?.[0] || own_off(c, m[2] ?? '')) { fine = 0; return; }
	if (++fine < 2) return;
	fine = 0;
	fs.unlink(MINE);
	core.confirm();
}

let searching = null, silent = null, looked = null, tries = 0;

function tick() {
	let c = core.cursor();
	if (c.get('wireless', STA) != 'wifi-iface') { searching = silent = null; return confirm_left(c); }
	let radio = c.get('wireless', STA, 'device'), why = c.get('wireless', STA, 'dm_parked'), t = core.mono();
	if (c.get('wireless', STA, 'disabled') != '1') {
		looked = t;
		if (linked(sta_ifname())) {
			searching = null; tries = 0;
			if (same_network()) return park(c, 'same');
			if (!own_off(c, radio)) { silent = null; return confirm_own(); }
			fine = 0;
			// Connected, but at the cost of your own WiFi: 20 MHz works
			// wherever the other network does. If not, your own goes first.
			silent ??= t;
			if (t - silent < own_wait(+(c.get('wireless', radio, 'channel') ?? 0))) return;
			silent = null;
			if (!narrow(c, radio, 20)) return park(c, 'channel');
			c.commit('wireless');
			return reload('your own WiFi did not start next to the WiFi uplink: trying it with 20 MHz');
		}
		silent = null; fine = 0;
		if (!own_wifi(c, radio)) { searching = null; return; }
		searching ??= t;
		if (t - searching < PARK_AFTER) return;
		searching = null;
		tries++;
		return park(c, 'range');
	}
	searching = silent = null;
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

return { scan, status, connect, disconnect, leave, apply_leave, enc_of, tick };
