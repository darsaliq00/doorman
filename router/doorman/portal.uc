// Doorman guest login page: people on the guest WiFi first see a page with
// your text and a Connect button (and a code, if you set one). Until then
// they have no internet.
//
// Phones look for such a page by themselves: they open a plain http address
// when they join a WiFi. nftables sends that to a small web server on the
// router (port 8098), which shows /cgi-bin/portal for every address.
// Allowed devices are in an nft set whose entries expire by themselves. The
// table is separate from Doorman's other rules, so changing a device doesn't
// log guests out.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PORT = 8098;
const HOME = '/www-doorman-portal';
const FILE = core.RUN + '/portal.nft';
const TABLE = 'inet doorman_portal';

function conf(c) {
	return {
		on: c.get('doorman', 'portal', 'on') == '1',
		title: c.get('doorman', 'portal', 'title') ?? 'Guest WiFi',
		message: c.get('doorman', 'portal', 'message') ?? 'Welcome! Tap Connect to use the internet.',
		code: c.get('doorman', 'portal', 'code') ?? '',
		hours: +(c.get('doorman', 'portal', 'hours') ?? 12),
	};
}

// The guest network's live interfaces. Not only "device" in its settings:
// a guest network made in LuCI often has none, and its WiFi networks then
// carry the traffic themselves (#18).
function guest_devs(c) {
	let out = {};
	let add = (d) => { if (type(d) == 'string' && match(d, /^[A-Za-z0-9_.@-]{1,15}$/s)) out[d] = true; };
	let st = core.parse_json(core.sh('ubus call network.interface.guest status 2>/dev/null'), null) ?? {};
	if (c.get('network', 'guest') == 'interface') {
		add(st.l3_device); add(st.device);
		add(c.get('network', 'guest', 'device'));
		let names = require('doorman.wifi').ifnames();
		c.foreach('wireless', 'wifi-iface', (s) => {
			let nets = type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ');
			if ('guest' in nets && s.disabled != '1') add(names[s['.name']]);
		});
	}
	return keys(out);
}

function guest_dev(c) { let d = guest_devs(c); return length(d) ? d : null; }

function nft_set(devs) { return '{ ' + join(', ', map(devs, (d) => '"' + d + '"')) + ' }'; }

// Devices let in now: mac -> seconds left.
function allowed() {
	let j = core.parse_json(core.sh('nft -j list set ' + TABLE + ' ok 2>/dev/null'), {}), out = {};
	for (let o in j.nftables ?? []) for (let e in o.set?.elem ?? [])
		if (e.elem?.val) out[lc(e.elem.val)] = e.elem.expires ?? 0;
	return out;
}

function remove_rules() { system('nft delete table ' + TABLE + ' 2>/dev/null'); }

function apply_rules() {
	let c = core.cursor(), devs = guest_devs(c);
	if (!conf(c).on || !length(devs)) { remove_rules(); return true; }
	let dev = nft_set(devs);
	let keep = [];
	for (let mac, left in allowed()) if (left > 0) push(keep, sprintf('%s timeout %ds', mac, left));
	core.ensure_dir(core.RUN);
	fs.writefile(FILE, `table ${TABLE} {}
delete table ${TABLE}
table ${TABLE} {
	set ok { type ether_addr; flags timeout; ${length(keep) ? 'elements = { ' + join(', ', keep) + ' }' : ''} }
	chain to_page {
		type nat hook prerouting priority dstnat - 10; policy accept;
		iifname ${dev} ether saddr != @ok tcp dport 80 redirect to :${PORT}
	}
	chain hold {
		type filter hook forward priority filter - 6; policy accept;
		iifname ${dev} ether saddr != @ok meta l4proto tcp reject with tcp reset
		iifname ${dev} ether saddr != @ok drop
	}
}
`);
	return system('nft -f ' + FILE + ' >/dev/null 2>&1') == 0;
}

function status(show_code) {
	let c = core.cursor(), f = conf(c), guests = [];
	if (f.on) {
		let names = {};
		for (let line in split(fs.readfile('/tmp/dhcp.leases') ?? '', '\n')) {
			let w = split(trim(line), ' ');
			if (length(w) >= 4) names[lc(w[1])] = { ip: w[2], name: w[3] != '*' ? w[3] : '' };
		}
		for (let mac, left in allowed()) push(guests, { mac, left, ip: names[mac]?.ip ?? '', name: names[mac]?.name ?? '' });
	}
	let has_code = length(f.code) > 0;
	if (!show_code) delete f.code;
	return { ...f, has_code, exists: !!guest_dev(c), guests };
}

// f: { on, title, message, code, hours }
function set(f) {
	f ??= {};
	let c = core.cursor();
	if (f.on && !guest_dev(c)) return { error: c.get('network', 'guest') ? 'the guest network isn\'t running: turn guest WiFi on first' : 'set up guest WiFi first' };
	let text = (x, n) => substr(trim(replace('' + (x ?? ''), /[[:cntrl:]]+/g, ' ')), 0, n);
	if (f.on) {
		let code = text(f.code, 32), hours = int(f.hours ?? 12);
		if (length(code) && length(code) < 4) return { error: 'the code needs at least 4 characters (or leave it empty)' };
		if (!(hours >= 1 && hours <= 720)) return { error: 'hours must be 1-720' };
		c.set('doorman', 'portal', 'portal');
		c.set('doorman', 'portal', 'on', '1');
		c.set('doorman', 'portal', 'title', text(f.title, 60) || 'Guest WiFi');
		c.set('doorman', 'portal', 'message', text(f.message, 500) || 'Welcome! Tap Connect to use the internet.');
		c.set('doorman', 'portal', 'hours', '' + hours);
		if (length(code)) c.set('doorman', 'portal', 'code', code); else c.delete('doorman', 'portal', 'code');
		c.set('uhttpd', 'doorman_portal', 'uhttpd');
		c.set('uhttpd', 'doorman_portal', 'listen_http', ['0.0.0.0:' + PORT]);
		c.set('uhttpd', 'doorman_portal', 'home', HOME);
		c.set('uhttpd', 'doorman_portal', 'cgi_prefix', '/cgi-bin');
		c.set('uhttpd', 'doorman_portal', 'error_page', '/cgi-bin/portal');
		c.set('uhttpd', 'doorman_portal', 'no_dirlists', '1');
		c.set('uhttpd', 'doorman_portal', 'rfc1918_filter', '0');
		c.set('uhttpd', 'doorman_portal', 'max_requests', '4');
		c.set('uhttpd', 'doorman_portal', 'script_timeout', '20');
		c.set('firewall', 'doorman_portal', 'rule');
		c.set('firewall', 'doorman_portal', 'name', 'Doorman-Guest-Login-Page');
		c.set('firewall', 'doorman_portal', 'src', require('doorman.wifi').guest_zone(c));
		c.set('firewall', 'doorman_portal', 'proto', 'tcp');
		c.set('firewall', 'doorman_portal', 'dest_port', '' + PORT);
		c.set('firewall', 'doorman_portal', 'target', 'ACCEPT');
	} else {
		if (c.get('doorman', 'portal')) c.set('doorman', 'portal', 'on', '0');
		c.delete('uhttpd', 'doorman_portal');
		c.delete('firewall', 'doorman_portal');
	}
	for (let x in ['doorman', 'uhttpd', 'firewall']) c.commit(x);
	system('/etc/init.d/uhttpd reload >/dev/null 2>&1; /etc/init.d/firewall reload >/dev/null 2>&1');
	if (!apply_rules()) {
		remove_rules();
		return { error: 'the firewall didn\'t take the guest page\'s rules; guests get internet without it' };
	}
	core.bump();
	return { ok: true };
}

function let_in(mac, hours) {
	if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s)) return false;
	return system(sprintf('nft delete element %s ok { %s } 2>/dev/null; nft add element %s ok { %s timeout %dh } 2>/dev/null',
		TABLE, mac, TABLE, mac, hours)) == 0;
}

function kick(mac) {
	mac = lc('' + (mac ?? ''));
	if (!match(mac, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s)) return { error: 'bad mac' };
	system(sprintf('nft delete element %s ok { %s } 2>/dev/null', TABLE, mac));
	return { ok: true };
}

// The MAC of a guest asking for the page, only when on the guest network.
function mac_of(ip) {
	if (!match('' + ip, /^[0-9a-fA-F.:]+$/s)) return null;
	for (let dev in guest_devs(core.cursor())) {
		let m = match(core.sh(sprintf('ip neigh show %s dev %s 2>/dev/null', replace('' + ip, /^::ffff:/, ''), dev)), /lladdr ([0-9a-f:]{17})/);
		if (m) return m[1];
	}
	return null;
}

return { status, set, conf, apply_rules, remove_rules, allowed, let_in, kick, mac_of };
