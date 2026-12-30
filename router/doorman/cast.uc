// Casting between networks: a phone in the main network finds Chromecasts,
// AirPlay speakers, printers and TVs that live in a separate one (networks.uc).
//
// Devices announce themselves with questions and answers to everybody around
// (mDNS on port 5353, SSDP on 1900), and those end at the edge of a network.
// A small program, udp-broadcast-relay-redux, repeats them in the chosen ones.
// The main network may then open connections to the devices there, not the
// other way round. One exception: a TV answers an SSDP question straight to
// the phone that asked, so that answer is let through for a few seconds, to
// the phone and port that asked and no other.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PACKAGE = 'udp-broadcast-relay-redux';
const BIN = '/usr/sbin/udp-broadcast-relay-redux';
const CONF = 'udp_broadcast_relay_redux';
const SETS = '/etc/doorman/cast-sets.nft', RULES = '/etc/doorman/cast-forward.nft';
const RELOAD = ['/etc/init.d/firewall reload', '/etc/init.d/udp-broadcast-relay-redux enable', '/etc/init.d/udp-broadcast-relay-redux restart'];
const ASKED = 10;              // seconds a TV has to answer

function chosen(c) { let l = c.get('doorman', 'cast', 'network'); return type(l) == 'array' ? l : l ? [l] : []; }

function why() {
	if (require('doorman.mode').behind()) return 'behind';
	if (!fs.stat('/sbin/fw4')) return 'old';
	return null;
}

function status() {
	let on = chosen(core.cursor()), nets = require('doorman.networks').list().networks, w = why();
	return {
		can: !w, why: w, installed: !!fs.stat(BIN), package: PACKAGE,
		running: length(on) ? system('pidof udp-broadcast-relay-redux >/dev/null 2>&1') == 0 : false,
		networks: map(filter(nets, (n) => !n.main), (n) => ({ name: n.name, ssid: n.ssids[0]?.ssid ?? null, guest: n.name == 'guest', on: n.name in on })),
	};
}

// The two files the firewall includes. main and nets are device names.
function files(main, nets) {
	return {
		[SETS]: `# Doorman: casting between networks (cast.uc)
set doorman_asked { type ipv4_addr . inet_service; flags dynamic,timeout; timeout ${ASKED}s; }
chain doorman_ask {
	type filter hook prerouting priority mangle; policy accept;
	iifname "${main}" ip daddr 239.255.255.250 udp dport 1900 update @doorman_asked { ip saddr . udp sport }
}
`,
		[RULES]: '# Doorman: casting between networks (cast.uc)\n' +
			sprintf('iifname { %s } oifname "%s" udp sport 1900 ip daddr . udp dport @doorman_asked accept\n', join(', ', map(nets, (n) => '"' + n + '"')), main),
	};
}

// names: the networks to cast to; none turns it off.
function set(names) {
	let c0 = core.cursor(), was = chosen(c0), all = require('doorman.networks').list().networks, w = why();
	names = uniq(filter(names ?? [], (n) => type(n) == 'string'));
	if (length(names)) {
		if (w) return { error: w == 'old' ? 'this needs OpenWrt 22.03 or newer' : 'set this on the main router' };
		if (!fs.stat(BIN)) return { error: 'the package ' + PACKAGE + ' is missing', package: PACKAGE };
	}
	let main = filter(all, (n) => n.main)[0], pick = filter(all, (n) => !n.main && (n.name in names));
	if (length(pick) != length(names)) return { error: 'no such network' };
	if (length(names) && !main) return { error: 'the main network was not found' };
	let dev = (n) => n.device;
	for (let n in [main, ...pick]) if (n && !match(dev(n) ?? '', /^[A-Za-z0-9_.-]{1,15}$/s)) return { error: 'this network has no device of its own' };
	if (length(names)) for (let f, t in files(dev(main), map(pick, dev))) fs.writefile(f, t);
	let configs = ['firewall', 'doorman', ...(fs.stat('/etc/config/' + CONF) ? [CONF] : [])];
	return core.apply(configs, RELOAD, (c) => {
		// Forwardings that were made for casting only go away again with it.
		let gone = filter(was, (n) => !(n in names)), mine = [];
		c.set('doorman', 'cast', 'cast');
		c.foreach('firewall', 'forwarding', (s) => { if (index(s['.name'], 'dm_cast_f_') == 0) { if (substr(s['.name'], 10) in gone) push(mine, s['.name']); } });
		for (let id in mine) c.delete('firewall', id);
		for (let n in gone) c.delete('firewall', 'dm_castin_' + n);
		for (let n in pick) {
			let r = 'dm_castin_' + n.name, has = false;
			c.foreach('firewall', 'forwarding', (s) => { if (s.src == main.zone && s.dest == n.zone && s.enabled != '0') has = true; });
			if (!has) {
				let id = 'dm_cast_f_' + n.name;
				c.set('firewall', id, 'forwarding'); c.set('firewall', id, 'src', main.zone); c.set('firewall', id, 'dest', n.zone);
			}
			// The router has to hear the announcements itself to repeat them.
			c.set('firewall', r, 'rule'); c.set('firewall', r, 'name', 'Doorman-cast-' + n.name); c.set('firewall', r, 'src', n.zone);
			c.set('firewall', r, 'family', 'ipv4'); c.set('firewall', r, 'proto', 'udp'); c.set('firewall', r, 'dest_ip', ['224.0.0.251', '239.255.255.250']);
			c.set('firewall', r, 'dest_port', '1900 5353'); c.set('firewall', r, 'target', 'ACCEPT');
		}
		for (let i in ['dm_cast_sets', 'dm_cast_rules']) c.delete('firewall', i);
		if (length(pick)) {
			let inc = (id, path, pos, chain) => {
				c.set('firewall', id, 'include'); c.set('firewall', id, 'type', 'nftables'); c.set('firewall', id, 'path', path); c.set('firewall', id, 'position', pos);
				if (chain) c.set('firewall', id, 'chain', chain);
			};
			inc('dm_cast_sets', SETS, 'table-prepend'); inc('dm_cast_rules', RULES, 'chain-prepend', 'forward');
			c.set('doorman', 'cast', 'network', map(pick, (n) => n.name));
		} else c.delete('doorman', 'cast', 'network');
		if (CONF in configs) for (let x in [['doorman_mdns', 91, 5353, '224.0.0.251', '1.1.1.1'], ['doorman_ssdp', 92, 1900, '239.255.255.250', null]]) {
			c.delete(CONF, x[0]);
			if (!length(pick)) continue;
			c.set(CONF, x[0], CONF); c.set(CONF, x[0], 'id', '' + x[1]); c.set(CONF, x[0], 'port', '' + x[2]);
			c.set(CONF, x[0], 'network', ['lan', ...map(pick, (n) => n.name)]); c.set(CONF, x[0], 'multicast', x[3]);
			// 1.1.1.1 is the program's word for "my own address in that network":
			// a Chromecast answers only questions from its own network.
			if (x[4]) c.set(CONF, x[0], 'src_override', x[4]);
		}
	});
}

return { status, set, files, PACKAGE };
