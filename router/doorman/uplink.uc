// Doorman WiFi uplink: the router gets its internet from another WiFi
// network (a neighbour's or a phone's hotspot, a main router without a
// cable run), like a travel router. One radio joins that network as a
// client (interface "wwan", in the internet zone); your own WiFi, LAN and
// DHCP stay as they are. The client and your WiFi on that radio share the
// upstream network's channel.
// Changes go through core.apply() (undone after 90 s unless confirmed).
'use strict';

let core = require('doorman.core');

const IFACE = 'wwan';
const STA = 'dm_uplink';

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
function scan() {
	let out = [];
	for (let radio, ri in radio_ifaces()) {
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
		address: live?.['ipv4-address']?.[0]?.address ?? '',
		gateway: (filter(live?.route ?? [], (r) => r.target == '0.0.0.0')[0])?.nexthop ?? '',
	};
}

function wan_zone(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (!z && ('wan' in as_list(s.network))) z = s; });
	return z;
}

// f: { radio, ssid, bssid?, channel, encryption, key }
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
	return core.apply(['network', 'wireless', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload'], (c) => {
		if (c.get('wireless', f.radio) != 'wifi-device') return { error: 'no such radio' };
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
		// The radio has to be on the upstream network's channel.
		if (+f.channel > 0) {
			// Remember the radio's own channel, for turning the uplink off.
			if (c.get('wireless', f.radio, 'dm_channel') == null)
				c.set('wireless', f.radio, 'dm_channel', c.get('wireless', f.radio, 'channel') ?? 'auto');
			c.set('wireless', f.radio, 'channel', '' + int(f.channel));
		}
		let z = wan_zone(c);
		if (!z) return { error: 'no internet (wan) firewall zone' };
		let nets = as_list(z.network);
		if (!(IFACE in nets)) c.set('firewall', z['.name'], 'network', [...nets, IFACE]);
	});
}

function disconnect() {
	return core.apply(['network', 'wireless', 'firewall'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload', 'wifi reload'], (c) => {
		if (c.get('wireless', STA) != 'wifi-iface') return { error: 'no WiFi uplink is set up' };
		let radio = c.get('wireless', STA, 'device');
		let ch = radio ? c.get('wireless', radio, 'dm_channel') : null;
		if (ch != null) { c.set('wireless', radio, 'channel', ch); c.delete('wireless', radio, 'dm_channel'); }
		c.delete('wireless', STA);
		c.delete('network', IFACE);
		let z = wan_zone(c);
		if (z) c.set('firewall', z['.name'], 'network', filter(as_list(z.network), (n) => n != IFACE));
	});
}

return { scan, status, connect, disconnect, enc_of };
