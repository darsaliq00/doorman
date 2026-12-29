// Doorman internet: one place for how this router gets its internet.
//   wan   - a cable from the modem/ISP on the WAN port: automatic (DHCP),
//           PPPoE (user name + password from the ISP) or a fixed address
//   wifi  - another WiFi network (uplink.uc)
//   ap    - a cable to the main router, as its access point (mode.uc)
// Changing the WAN goes through core.apply: if the app can't confirm it
// within 90 seconds, the router puts the old settings back.
'use strict';

import * as fs from 'fs';
let core = require('doorman.core');

function is_ip(x) {
	let m = match('' + x, /^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$/s);
	return m && +m[1] < 256 && +m[2] < 256 && +m[3] < 256 && +m[4] < 256;
}

function wan_status() {
	let c = core.cursor();
	if (c.get('network', 'wan') != 'interface') return null;
	let out = trim(core.sh('ubus call network.interface.wan status 2>/dev/null'));
	let live = match(out, /^\{/) ? core.parse_json(out, {}) : {};
	let dns = c.get('network', 'wan', 'dns');
	return {
		proto: c.get('network', 'wan', 'proto') ?? 'dhcp',
		disabled: c.get('network', 'wan', 'disabled') == '1',
		username: c.get('network', 'wan', 'username') ?? '',
		has_password: length(c.get('network', 'wan', 'password') ?? '') > 0,
		ipaddr: c.get('network', 'wan', 'ipaddr') ?? '',
		netmask: c.get('network', 'wan', 'netmask') ?? '',
		gateway: c.get('network', 'wan', 'gateway') ?? '',
		dns: type(dns) == 'array' ? join(' ', dns) : (dns ?? ''),
		device: c.get('network', 'wan', 'device') ?? '',
		up: !!live.up,
		uptime: live.uptime ?? 0,
		address: live['ipv4-address']?.[0]?.address ?? '',
		via: (filter(live.route ?? [], (r) => r.target == '0.0.0.0')[0])?.nexthop ?? '',
		pppoe_ok: !!fs.stat('/lib/netifd/proto/ppp.sh'),
	};
}

function status() {
	let mode = require('doorman.mode').status();
	let wifi = require('doorman.uplink').status();
	let wan = wan_status();
	let how = mode.mode != 'router' ? mode.mode : (wifi.on && !(wan?.up)) ? 'wifi' : 'wan';
	let online = system('ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1') == 0;
	// can_reconnect: the app shows "Reconnect now".
	return { how, online, mode, wifi, wan, can_reconnect: mode.mode == 'router' };
}

// f: { proto: 'dhcp' | 'pppoe' | 'static', username, password, ipaddr,
//      netmask, gateway, dns }
function wan_set(f) {
	f ??= {};
	let mode = require('doorman.mode').status();
	if (mode.by_hand) return { error: 'this router was made an access point without Doorman: change that in LuCI first' };
	if (mode.mode != 'router') return { error: 'this router is an access point now; switch back to router mode first' };
	let proto = f.proto;
	if (!(proto in ['dhcp', 'pppoe', 'static'])) return { error: 'pick automatic, PPPoE or fixed address' };
	if (proto == 'pppoe' && !fs.stat('/lib/netifd/proto/ppp.sh'))
		return { error: 'PPPoE support (ppp-mod-pppoe) is not installed on this router', need: 'ppp-mod-pppoe' };
	if (proto == 'static' && (!is_ip(f.ipaddr) || !is_ip(f.gateway) || (f.netmask && !is_ip(f.netmask))))
		return { error: 'a fixed address needs the address, netmask and gateway from your ISP' };
	let dns = filter(split(trim('' + (f.dns ?? '')), /[ ,]+/), (x) => length(x));
	for (let x in dns) if (!is_ip(x) && !match(x, /^[0-9a-fA-F:]+$/s)) return { error: 'bad DNS server ' + x };
	return core.apply(['network'], ['/etc/init.d/network reload'], (c) => {
		if (c.get('network', 'wan') != 'interface') return { error: 'this router has no WAN interface' };
		let old = c.get('network', 'wan', 'proto');
		c.set('network', 'wan', 'proto', proto);
		c.delete('network', 'wan', 'disabled');
		for (let k in ['ipaddr', 'netmask', 'gateway', 'username', 'password', 'service', 'ac'])
			if (!(proto == 'pppoe' && old == 'pppoe' && k == 'password' && !length('' + (f.password ?? ''))))
				c.delete('network', 'wan', k);
		if (proto == 'pppoe') {
			let user = trim('' + (f.username ?? ''));
			if (!length(user)) return { error: 'PPPoE needs the user name from your ISP' };
			c.set('network', 'wan', 'username', user);
			if (length('' + (f.password ?? ''))) c.set('network', 'wan', 'password', '' + f.password);
			else if (!c.get('network', 'wan', 'password')) return { error: 'PPPoE needs the password from your ISP' };
		}
		if (proto == 'static') {
			c.set('network', 'wan', 'ipaddr', f.ipaddr);
			c.set('network', 'wan', 'netmask', f.netmask || '255.255.255.0');
			c.set('network', 'wan', 'gateway', f.gateway);
		}
		if (length(dns)) { c.set('network', 'wan', 'dns', dns); if (proto != 'static') c.set('network', 'wan', 'peerdns', '0'); }
		else { c.delete('network', 'wan', 'dns'); c.delete('network', 'wan', 'peerdns'); }
	});
}

// Hang up and dial again, without a restart: devices, WiFi and the home
// network stay as they are. Some providers cut the connection a fixed time
// after it was made; doing it at night moves that moment.
function reconnect() {
	let c = core.cursor();
	if (require('doorman.mode').behind())
		return { error: 'this router is an access point: the main router makes the internet connection' };
	let name = require('doorman.system').wan_status().interface;
	if (!(name in ['wan', 'wwan'])) name = 'wan';
	if (c.get('network', name) != 'interface' || c.get('network', name, 'disabled') == '1')
		return { error: 'this router has no internet connection of its own to reconnect' };
	if (core.pending_change()) return { error: 'another change is waiting for confirmation' };
	require('doorman.outages').planned();
	// A moment later, so the answer still gets out when the app is away from home.
	system(sprintf('(sleep 2; ifup %s) >/dev/null 2>&1 </dev/null &', core.shq(name)));
	return { ok: true, interface: name };
}

return { status, wan_set, reconnect };
