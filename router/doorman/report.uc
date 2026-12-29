// Diagnostics for bug reports, and a self-check after Doorman is updated.
//
// bundle(): one text file with what's needed to see why something broke on a
// router: versions, Doorman's settings, firewall, DNS, WiFi, routes and the
// recent system log. Passwords, WiFi keys and tokens are replaced with ***.
//
// selfcheck(fix): after an update (setup.sh runs it) checks that devices can
// still get online: dnsmasq answers DNS, AdGuard Home (when DNS goes through
// it) is running, and the firewall and Doorman's rules are loaded. With fix,
// it repairs what it can and logs an event the app shows.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const SELFCHECK = core.RUN + '/selfcheck.json';

// Hide every key, password and token, also several on one line, in lines like
// `uci show` prints (name='value', 'more values', 'it'\''s') and in JSON.
const REDACT = 'sed -E' +
	' -e ' + core.shq("s/((key|pass|token|secret|psk)[a-z_0-9]*=)('[^']*'((\\\\'| )'[^']*')*|[^' ]*)/\\1'***'/Ig") +
	' -e ' + core.shq('s/("[a-z_0-9]*(key|pass|token|secret|psk)[a-z_0-9]*" *: *")([^"\\\\]|\\\\.)*/\\1***/Ig');

function run(cmd) { return core.sh('(' + cmd + ') 2>&1 | ' + REDACT); }

function section(title, cmd) {
	return '\n===== ' + title + ' =====\n' + (cmd ? run(cmd) : '') + '\n';
}

function bundle() {
	let ver = trim(fs.readfile('/usr/share/doorman/version') ?? '') || '?';
	let d = require('doorman.devices').list(), n = {};
	for (let x in d) n[x.state] = (n[x.state] ?? 0) + 1;
	let parts = [
		'Doorman diagnostics, ' + core.sh('date') + '\n',
		'Doorman ' + ver + '\n',
		section('System', 'cat /etc/openwrt_release; echo; ubus call system board; uptime; free; df -h / /overlay /tmp'),
		section('Self-check', 'cat ' + SELFCHECK),
		section('Doorman settings', 'uci show doorman'),
		section('Doorman devices') + sprintf('%J\n', { total: length(d), by_state: n, enforce: core.settings().enforce }),
		section('Doorman errors', 'for f in ' + core.RUN + '/nft_error ' + core.RUN + '/steer_check.json /tmp/doorman-uninstall.log ' +
			core.RUN + '/upgrade.log; do [ -s "$f" ] && { echo "--- $f"; tail -n 40 "$f"; }; done; true'),
		section('Activity log (last 40)', '/usr/bin/doorman log 40'),
		section('Interfaces', '{ ip -br link && ip -br addr; } 2>/dev/null || { ip -o link; ip -o addr; }; echo; ubus call network.interface dump | ' +
			"jsonfilter -e '@.interface[*]' 2>/dev/null | head -c 6000"),
		section('Routes', 'ip route; ip -6 route; ip rule'),
		section('Network config', 'uci show network'),
		section('DHCP / DNS config', 'uci show dhcp'),
		section('DNS', 'cat /tmp/resolv.conf.d/resolv.conf.auto 2>/dev/null; echo; ' +
			'pidof dnsmasq >/dev/null && echo dnsmasq: running || echo dnsmasq: NOT running; ' +
			'pidof AdGuardHome >/dev/null && echo AdGuardHome: running || echo AdGuardHome: not running; ' +
			'netstat -lnu 2>/dev/null | grep -E ":(53|5353|5354) "; ' +
			'echo "--- lookup via the router:"; nslookup -timeout=3 openwrt.org 127.0.0.1 2>&1 | tail -n 4'),
		section('Firewall config', 'uci show firewall'),
		section('nft tables', 'nft list tables'),
		section('Doorman nft rules', 'nft list table inet doorman 2>&1 | head -n 120; nft list table bridge doorman 2>&1 | head -n 60'),
		section('Internet', 'for h in ' + join(' ', core.PING_TARGETS) + ' openwrt.org; do ping -c 2 -W 2 $h 2>&1 | tail -n 3; done; ' +
			'echo "--- connection check, last 15 minutes:"; tail -n 15 ' + core.RUN + '/health.jsonl; cat ' + core.RUN + '/health.state'),
		section('WiFi config', 'uci show wireless'),
		section('WiFi status', 'ubus call network.wireless status | head -c 8000'),
		section('Installed packages', '[ -x /usr/bin/apk ] && apk info 2>/dev/null | sort | tr "\\n" " " || opkg list-installed 2>/dev/null | cut -d" " -f1 | tr "\\n" " "'),
		section('Kernel log (last 40)', 'dmesg | tail -n 40'),
		section('System log (last 300)', 'logread | tail -n 300'),
	];
	return { ok: true, name: sprintf('doorman-diagnostics-%s.txt', trim(core.sh('date +%Y%m%d-%H%M'))), text: join('', parts) };
}

// The router's own log, the newest [n] lines, for the app's System log page.
function syslog(n) {
	if (system('command -v logread >/dev/null 2>&1') != 0) return { error: 'this router keeps no system log (logread is missing)' };
	n = max(1, min(2000, int(n) || 500));
	return { text: run('logread | tail -n ' + n) };
}

function dns_ok() { return system('nslookup -timeout=3 openwrt.org 127.0.0.1 >/dev/null 2>&1') == 0; }
function wan_ok() { return system('ping -c 1 -W 3 1.1.1.1 >/dev/null 2>&1 || ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1') == 0; }

// Tailscale signed in, but tailscale0 without its 100.x address: traffic to
// the router's Tailscale IP is then forwarded and rejected instead of
// answered (seen after a failed first login). A restart re-applies it.
// Returns null when Tailscale isn't running or has no IP yet.
function ts_addr(fix) {
	let ip = trim(core.sh('tailscale ip -4 2>/dev/null | head -1'));
	if (!match(ip, /^100\./)) return null;
	let has = () => system(sprintf("ip -4 addr show dev tailscale0 2>/dev/null | grep -q 'inet %s/'", ip)) == 0;
	if (has()) return { ok: true, ip };
	if (!fix) return { ok: false, ip };
	system('/etc/init.d/tailscale restart >/dev/null 2>&1');
	for (let i = 0; i < 20 && !has(); i++) system('sleep 1');
	return { ok: has(), ip, fixed: has() };
}

function selfcheck(fix) {
	let checks = [], fixed = [];
	let add = (name, ok, note) => push(checks, { name, ok, note });

	// Firewall (fw4) and Doorman's own rules.
	let fw = system('nft list table inet fw4 >/dev/null 2>&1') == 0;
	if (!fw && fix) {
		system('/etc/init.d/firewall restart >/dev/null 2>&1');
		fw = system('nft list table inet fw4 >/dev/null 2>&1') == 0;
		if (fw) push(fixed, 'restarted the firewall');
	}
	add('firewall', fw);

	// Can fw4 build its rules? If not, the next firewall reload (e.g. after
	// an update) leaves LAN devices without NAT. A second zone for
	// tailscale0 is the case Doorman can cause and repair (ts-zone.sh).
	let fw4_check = () => core.sh('fw4 check 2>&1 | grep -v "^\\[!\\] Automatically including"; echo "rc=$?"');
	let out = fw4_check(), fw4_ok = !!match(out, /passes nftables check/);
	if (!fw4_ok && fix && match(out, /tailscale/)) {
		system('sh /usr/share/doorman/ts-zone.sh >/dev/null 2>&1');
		out = fw4_check(); fw4_ok = !!match(out, /passes nftables check/);
		if (fw4_ok) {
			system('/etc/init.d/firewall reload >/dev/null 2>&1');
			push(fixed, 'removed a second firewall zone for Tailscale that stopped the firewall from loading');
		}
	}
	add('fw4_rules', fw4_ok, fw4_ok ? null : 'the firewall can\'t load its rules: ' +
		trim(substr(replace(out, /rc=[0-9]+\s*$/, ''), 0, 300)));

	// Two fixed-address entries for one address stop the DHCP server.
	if (fix) {
		let n = require('doorman.lan').fixed_repair();
		if (n) push(fixed, sprintf('removed %d double fixed address entr%s that stopped the DHCP server', n, n == 1 ? 'y' : 'ies'));
	}

	let ts = ts_addr(fix);
	if (ts) {
		if (ts.fixed) push(fixed, 'restarted Tailscale: it was signed in but had no address, so the app could not reach the router');
		add('tailscale', ts.ok, ts.ok ? null : sprintf('Tailscale is signed in as %s but that address is not on tailscale0', ts.ip));
	}

	let dev = require('doorman.devices');
	let rules = system('nft list table inet doorman >/dev/null 2>&1') == 0;
	if (!rules && fix) {
		dev.apply_rules();
		rules = system('nft list table inet doorman >/dev/null 2>&1') == 0;
		if (rules) push(fixed, "reloaded Doorman's firewall rules");
	}
	add('doorman_rules', rules, rules ? null : dev.rules_error());

	// Protection on with nothing approved holds back every device.
	let list = dev.list();
	let approved = length(filter(list, (d) => d.state == 'approved'));
	add('approved', !(core.settings().enforce && approved == 0 && length(list) > 0),
		approved == 0 ? 'protection is on and no device is approved' : null);

	// A DNS forwarder on this router (127.0.0.1#PORT) that nothing answers,
	// e.g. left behind by a removed DNS proxy: devices' lookups stall on it.
	// Not Doorman's, so it is reported, not removed.
	let dead = [], cur = core.cursor();
	cur.foreach('dhcp', 'dnsmasq', (s) => {
		for (let srv in (type(s.server) == 'array' ? s.server : (s.server ? [s.server] : []))) {
			let m = match(srv, /^(127\.0\.0\.1|::1)#([0-9]+)$/s);
			if (m && system(sprintf("netstat -lnu 2>/dev/null | grep -q ':%s '", m[2])) != 0) push(dead, srv);
		}
	});
	add('dns_forwarder', !length(dead), length(dead) ? sprintf('DNS is sent to %s, but nothing answers there (remove it under Network > DHCP and DNS > Forwards)', join(', ', dead)) : null);

	// DNS: only meaningful when the router itself is online.
	if (!wan_ok()) add('dns', true, 'skipped: the router has no internet');
	else {
		let ok = dns_ok();
		if (!ok && fix) {
			let ag = require('doorman.adguard');
			if (ag.wired()) {
				if (!ag.running()) {
					system('/etc/init.d/adguardhome restart >/dev/null 2>&1; sleep 5');
					ok = dns_ok();
					if (ok) push(fixed, 'started AdGuard Home again');
				}
				if (!ok) {
					// AdGuard isn't answering: send DNS straight out so devices stay online.
					ag.unwire();
					system('sleep 2');
					ok = dns_ok();
					if (ok) push(fixed, "AdGuard Home wasn't answering, so DNS no longer goes through it (turn it back on in AdGuard)");
				}
			}
			if (!ok) {
				system('/etc/init.d/dnsmasq restart >/dev/null 2>&1; sleep 3');
				ok = dns_ok();
				if (ok) push(fixed, 'restarted dnsmasq (DNS)');
			}
		}
		add('dns', ok);
	}

	let bad = filter(checks, (c) => !c.ok);
	let r = { at: time(), ok: !length(bad), checks, fixed };
	core.write_json(SELFCHECK, r);
	if (length(fixed) || length(bad))
		core.event('selfcheck', { fixed, failed: map(bad, (c) => c.name + (c.note ? ': ' + c.note : '')) });
	return r;
}

function last_selfcheck() { return core.read_json(SELFCHECK, null); }

return { bundle, syslog, selfcheck, last_selfcheck, ts_addr };
