// Doorman speed limits: a device's internet download and upload held under a
// number of kbit/s, by dropping what goes over it (nftables "limit"), so no
// extra packages and no traffic shaper to clash with SQM.
//
// Upload is matched on the device's MAC. Download has no MAC to match yet
// where the router forwards it, so the addresses the device sends from (IPv4
// and IPv6) are noted in a set and its download is matched on those. Traffic
// inside the LAN and the router's own pages don't pass here and stay fast.
'use strict';

const MIN = 64, MAX = 10000000;      // kbit/s

// A device's limit from its config section, or null.
function read(s) {
	let down = +(s.speed_down ?? 0), up = +(s.speed_up ?? 0);
	return down > 0 || up > 0 ? { down, up, on: s.speed_off != '1' } : null;
}

// Write { down, up, on } (kbit/s, 0 = no limit that way), or null to remove.
// Returns an error, or null.
function save(c, sec, l) {
	let v = {};
	for (let k in ['down', 'up']) {
		v[k] = int(l?.[k] ?? 0);
		if (type(v[k]) != 'int' || v[k] < 0 || v[k] > MAX || (v[k] > 0 && v[k] < MIN))
			return sprintf('speeds must be between %d kbit/s and %d Gbit/s', MIN, MAX / 1000000);
	}
	for (let k in ['down', 'up'])
		if (v[k]) c.set('doorman', sec, 'speed_' + k, '' + v[k]);
		else c.delete('doorman', sec, 'speed_' + k);
	if ((v.down || v.up) && l.on === false) c.set('doorman', sec, 'speed_off', '1');
	else c.delete('doorman', sec, 'speed_off');
	return null;
}

// The rules, for Doorman's own table (devices.apply_rules).
function rules(devs, norm_mac, lan) {
	let sets = '', up = '', down = '', done = {};
	for (let d in devs) {
		let mac = norm_mac(d.mac), l = d.speed;
		if (!mac || !l?.on || done[mac]) continue;
		done[mac] = true;
		let id = replace(mac, /:/g, '');
		// The burst is what may pass at once: a fifth of a second's worth, and
		// never so little that a few full packets already go over it.
		let over = (kbit) => {
			let rate = int(kbit * 125);
			return sprintf('limit rate over %d bytes/second burst %d bytes counter drop', rate, max(int(rate / 5), 15000));
		};
		if (l.up) up += sprintf('\t\tiifname "%s" ether saddr %s %s comment "doorman: speed"\n', lan, mac, over(l.up));
		if (!l.down) continue;
		sets += sprintf('\tset slow4_%s { type ipv4_addr; size 64; flags dynamic,timeout; timeout 10m; }\n', id) +
			sprintf('\tset slow6_%s { type ipv6_addr; size 256; flags dynamic,timeout; timeout 10m; }\n', id);
		up = sprintf('\t\tiifname "%s" ether saddr %s update @slow4_%s { ip saddr }\n', lan, mac, id) +
			sprintf('\t\tiifname "%s" ether saddr %s update @slow6_%s { ip6 saddr }\n', lan, mac, id) + up;
		// One bucket for both address kinds, so it isn't twice the speed.
		down += sprintf('\tchain slow_%s {\n\t\t%s comment "doorman: speed"\n\t}\n', id, over(l.down));
		up += sprintf('\t\toifname "%s" ip daddr @slow4_%s jump slow_%s\n', lan, id, id) +
			sprintf('\t\toifname "%s" ip6 daddr @slow6_%s jump slow_%s\n', lan, id, id);
	}
	if (!length(up)) return '';
	return sets + down + '\tchain slow {\n\t\ttype filter hook forward priority filter - 3; policy accept;\n' + up + '\t}\n';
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

return { read, save, rules, offload_off };
