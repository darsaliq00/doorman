// Doorman WiFi: networks, radios, connected clients, guest network.
// Changes go through core.apply(), so a bad change undoes itself unless the
// app confirms it.
'use strict';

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
	let c = core.cursor(), names = ifnames(), out = [];
	c.foreach('wireless', 'wifi-iface', (s) => {
		if ((s.mode ?? 'ap') != 'ap') return;
		let ifn = names[s['.name']];
		push(out, {
			id: s['.name'], ssid: s.ssid ?? '', radio: s.device, network: s.network ?? '',
			encryption: s.encryption ?? 'none', key: reveal ? (s.key ?? '') : null,
			hidden: s.hidden == '1', enabled: s.disabled != '1', isolate: s.isolate == '1',
			guest: (s.network ?? '') == GUEST_NET, ifname: ifn ?? '',
			clients: ifn ? clients(ifn) : [],
		});
	});
	return out;
}

function valid_ssid(x) { return length(x) >= 1 && length(x) <= 32; }
function valid_key(x) { return length(x) >= 8 && length(x) <= 63; }

const RELOAD = ['wifi reload'];

function set_network(id, f) {
	return core.apply(['wireless'], RELOAD, (c) => {
		if (c.get('wireless', id) != 'wifi-iface') return { error: 'unknown network' };
		if ('ssid' in f) { if (!valid_ssid(f.ssid)) return { error: 'name must be 1-32 characters' }; c.set('wireless', id, 'ssid', f.ssid); }
		if ('key' in f) {
			if (!valid_key(f.key)) return { error: 'password must be 8-63 characters' };
			c.set('wireless', id, 'key', f.key);
			if ((c.get('wireless', id, 'encryption') ?? 'none') == 'none') c.set('wireless', id, 'encryption', 'sae-mixed');
		}
		if ('hidden' in f) c.set('wireless', id, 'hidden', f.hidden ? '1' : '0');
		if ('enabled' in f) c.set('wireless', id, 'disabled', f.enabled ? '0' : '1');
	});
}

function set_radio(id, f) {
	return core.apply(['wireless'], RELOAD, (c) => {
		if (c.get('wireless', id) != 'wifi-device') return { error: 'unknown radio' };
		if ('channel' in f) {
			let ch = '' + f.channel;
			if (ch != 'auto' && !match(ch, /^[0-9]{1,3}$/)) return { error: 'bad channel' };
			c.set('wireless', id, 'channel', ch);
		}
		if ('htmode' in f) {
			if (!match('' + f.htmode, /^(HT|VHT|HE|EHT)(20|40|80|160|320)$/)) return { error: 'bad width' };
			c.set('wireless', id, 'htmode', f.htmode);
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

function guest_status(reveal) {
	let c = core.cursor();
	let ifaces = filter(networks(reveal), (n) => n.guest);
	return {
		exists: !!c.get('network', GUEST_NET),
		enabled: length(ifaces) > 0 && length(filter(ifaces, (n) => n.enabled)) > 0,
		subnet: c.get('network', GUEST_NET, 'ipaddr') ?? '',
		networks: ifaces,
		off_at: +(c.get('doorman', 'guest', 'off_at') ?? 0),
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
		c.commit('doorman');
	});
}

function guest_enable(on) {
	return core.apply(['wireless'], RELOAD, (c) => {
		let n = 0;
		c.foreach('wireless', 'wifi-iface', (s) => {
			if (s.network == GUEST_NET) { c.set('wireless', s['.name'], 'disabled', on ? '0' : '1'); n++; }
		});
		if (!n) return { error: 'guest network not set up' };
		if (!on) { c.delete('doorman', 'guest', 'off_at'); c.commit('doorman'); }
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

return { radios, networks, set_network, set_radio, restart, guest_status, guest_setup, guest_enable, guest_timer };
