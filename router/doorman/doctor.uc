// Doorman doctor: checks whether this router can run Doorman and what to fix.
//
// Works before Doorman is installed (install.sh runs it first), so it only
// uses ucode's own modules, never the other doorman.* files.
//
//   doorman doctor            readable checklist
//   doorman doctor --json     the same as JSON (the app shows this)
//   doorman doctor --report   one line for the tested-routers list
'use strict';

let fs = require('fs');

function sh(cmd) {
	let p = fs.popen(cmd + ' 2>/dev/null');
	if (!p) return '';
	let out = p.read('all') ?? '';
	p.close();
	return trim(out);
}

function has(...paths) {
	for (let p in paths) if (fs.stat(p)) return true;
	return false;
}

function kv_file(path) {
	let out = {};
	for (let line in split(fs.readfile(path) ?? '', '\n')) {
		let m = match(line, /^([A-Z_]+)='?([^']*)'?$/s);
		if (m) out[m[1]] = m[2];
	}
	return out;
}

function meminfo_kb(key) {
	for (let line in split(fs.readfile('/proc/meminfo') ?? '', '\n')) {
		let m = match(line, /^([A-Za-z]+):\s+([0-9]+)/);
		if (m && m[1] == key) return +m[2];
	}
	return 0;
}

function free_flash_kb() {
	// Firmware that runs from RAM: the root is a tmpfs, packages are kept in /usr.
	let ram = match(fs.readfile('/proc/mounts') ?? '', /(^|\n)[^ ]+ \/ tmpfs /);
	for (let mnt in ram ? ['/usr'] : ['/overlay', '/']) {
		let line = sh('df -k ' + mnt + ' | tail -1');
		let f = split(replace(line, /\s+/g, ' '), ' ');
		if (length(f) >= 4 && match(f[3], /^[0-9]+$/s)) return +f[3];
	}
	return null;
}

function uci_get(cfg, sec, opt) {
	try {
		let c = require('uci').cursor();
		return c.get(cfg, sec, opt);
	} catch (e) {
		return null;
	}
}

// The firewall zone Tailscale is in. It can be Doorman's own section or one
// made by hand, often without a section name (see ts-zone.sh).
function ts_zone() {
	let found = null;
	let words = (v) => split(type(v) == 'array' ? join(' ', v) : '' + (v ?? ''), /\s+/);
	try {
		require('uci').cursor().foreach('firewall', 'zone', (s) => {
			if (!s.name || found) return;
			if ('tailscale0' in words(s.device) || 'tailscale' in words(s.network) || s.name == 'tailscale') found = s;
		});
	} catch (e) { }
	return found;
}

// Small-router mode: chosen by the user (doorman.main.small = 1/0), or
// automatically for routers with little RAM or flash.
const SMALL_RAM_KB = 131072;   // 128 MB
const SMALL_FLASH_KB = 2048;   // 2 MB free

function small_auto() {
	let ram = meminfo_kb('MemTotal'), flash = free_flash_kb();
	return (ram > 0 && ram <= SMALL_RAM_KB) || (flash != null && flash < SMALL_FLASH_KB);
}

function small_mode() {
	let v = uci_get('doorman', 'main', 'small');
	if (v == '1') return { on: true, why: 'turned on' };
	if (v == '0') return { on: false, why: 'turned off' };
	let on = small_auto();
	return { on, why: on ? 'automatic: little RAM or flash' : 'automatic' };
}

function release() {
	let r = kv_file('/etc/openwrt_release');
	let v = r.DISTRIB_RELEASE ?? '';
	let m = match(v, /^([0-9]+)\.([0-9]+)/);
	return {
		version: v, revision: r.DISTRIB_REVISION ?? '', target: r.DISTRIB_TARGET ?? '',
		arch: r.DISTRIB_ARCH ?? '', major: m ? +m[1] : null, minor: m ? +m[2] : null,
		snapshot: v == 'SNAPSHOT' || index(v, 'SNAPSHOT') >= 0,
	};
}

function checks() {
	let out = [];
	let add = (id, level, title, detail, fix) =>
		push(out, { id, level, title, detail: detail ?? '', fix: fix ?? '' });

	let apk = has('/usr/bin/apk');
	let inst = (p) => apk ? 'apk update && apk add ' + p : 'opkg update && opkg install ' + p;
	let rel = release();
	let installed = has('/usr/bin/doorman') && has('/etc/config/doorman');

	// --- Needed -------------------------------------------------------------
	if (rel.snapshot || (rel.major ?? 0) >= 23)
		add('openwrt', 'ok', 'OpenWrt ' + rel.version, rel.target);
	else if (rel.major == 22)
		add('openwrt', 'warn', 'OpenWrt ' + rel.version, 'Older than the tested releases (23.05 and newer).',
			'Upgrading to a current release is recommended.');
	else
		add('openwrt', 'fail', 'OpenWrt ' + (rel.version || 'unknown'),
			'Doorman needs OpenWrt 22.03 or newer (firewall4 / nftables).',
			'Upgrade the router to a current OpenWrt release.');

	if (has('/sbin/fw4') && has('/usr/sbin/nft'))
		add('firewall', 'ok', 'Firewall4 (nftables)');
	else
		add('firewall', 'fail', 'Firewall4 (nftables) missing',
			has('/usr/sbin/iptables') ? 'This router uses the old iptables firewall (fw3).' : '',
			'Doorman needs firewall4, which comes with OpenWrt 22.03 and newer.');

	let uci_ok = false;
	try { require('uci'); uci_ok = true; } catch (e) {}
	if (uci_ok) add('ucode', 'ok', 'ucode with fs and uci modules');
	else add('ucode', 'fail', 'ucode uci module missing', '', inst('ucode-mod-uci'));

	if (has('/usr/sbin/uhttpd')) add('uhttpd', 'ok', 'uhttpd web server');
	else add('uhttpd', 'fail', 'uhttpd web server missing', 'The app talks to Doorman through uhttpd.', inst('uhttpd'));

	// Holding new devices on WiFi and LAN ports needs nftables' bridge family.
	if (has('/usr/sbin/nft')) {
		let bridge = sh('nft list tables bridge | grep -c doorman') != '0' ||
			system('nft add table bridge doorman_probe >/dev/null 2>&1 && nft delete table bridge doorman_probe >/dev/null 2>&1') == 0;
		if (bridge) add('bridge', 'ok', 'Bridge filtering (new-device hold works on WiFi and LAN)');
		else add('bridge', 'warn', 'Bridge filtering missing', 'New devices are cut off from the internet, but can still reach other devices on the LAN.', inst('kmod-nft-bridge'));
	}

	// Offloaded connections skip the forward chain, so Doorman's block,
	// pause, speed limits and data counting can miss traffic that was already flowing.
	if (sh("uci -q show firewall | grep -E \"\\.flow_offloading(_hw)?='1'\"") != '')
		add('offload', 'warn', 'Flow offloading is on',
			'Connections that are already running can skip Doorman\'s block, pause, speed limits and data counting. Turn it off under Network > Firewall if that matters to you.', '');

	if (has('/usr/bin/hexdump', '/bin/hexdump') || system('busybox hexdump --help >/dev/null 2>&1') == 0)
		add('tools', 'ok', 'Basic tools (hexdump, ping, uclient-fetch)');
	else
		add('tools', 'fail', 'hexdump missing', 'Needed to create the app token.', 'Use a standard OpenWrt build (busybox with hexdump).');

	// --- Remote access (the app connects over Tailscale) -----------------------
	if (!has('/usr/sbin/tailscale', '/usr/bin/tailscale'))
		add('tailscale', 'info', 'Tailscale not installed', 'Only needed for the app away from home. At home the app works without it, and so does the Telegram bot, from anywhere.',
			inst('tailscale') + ' && tailscale up');
	else {
		let ip = sh('tailscale ip -4 | head -1');
		if (match(ip, /^100\./)) add('tailscale', 'ok', 'Tailscale up', ip);
		else add('tailscale', 'warn', 'Tailscale installed, not signed in yet', 'doorman pair signs it in with a QR code.',
			'Run: doorman pair');
	}

	// --- Network --------------------------------------------------------------
	let port_owner = uci_get('uhttpd', 'doorman', 'home');
	if (port_owner) add('port', 'ok', 'Port 8099 (Doorman API)', 'In use by Doorman.');
	else if (match(sh('netstat -ltn'), /:8099 /))
		add('port', 'fail', 'Port 8099 is taken', 'Another program listens on 8099.', 'Stop that program or move it to another port.');
	else add('port', 'ok', 'Port 8099 is free');

	if (has('/tmp/dhcp.leases') || has('/usr/sbin/dnsmasq'))
		add('dhcp', 'ok', 'dnsmasq DHCP (device names)');
	else
		add('dhcp', 'warn', 'dnsmasq not found', 'Devices will show without names.', '');

	let year = +(sh('date +%Y'));
	if (year >= 2025) add('time', 'ok', 'Clock is set', sh('date "+%Y-%m-%d %H:%M"'));
	else add('time', 'warn', 'Clock looks wrong (' + year + ')', 'Schedules and the health graph need the right time.',
		'Check internet access and NTP: System → System → Time Synchronization.');

	// --- Resources ------------------------------------------------------------
	let ram = meminfo_kb('MemTotal'), avail = meminfo_kb('MemAvailable'), flash = free_flash_kb();
	let sm = small_mode();
	add('ram', ram <= 65536 ? 'warn' : 'ok', sprintf('RAM %d MB (%d MB free)', ram / 1024, avail / 1024),
		ram <= 65536 ? 'Very little RAM: Doorman runs in small-router mode.' : '');
	if (flash != null)
		add('flash', flash < 600 ? (installed ? 'warn' : 'fail') : (flash < SMALL_FLASH_KB ? 'warn' : 'ok'),
			sprintf('Free flash %d KB', flash),
			flash < 600 ? 'Doorman needs about 120 KB, plus room for optional extras.' : '',
			flash < 600 ? 'Free some space (remove unused packages).' : '');
	add('small', 'info', 'Small-router mode ' + (sm.on ? 'ON' : 'off'), sm.why +
		(sm.on ? '. Health check every 5 minutes, 12-hour history, no speed or bufferbloat test, no data-usage counter.' : ''),
		sm.on ? '' : '');

	// --- Optional extras --------------------------------------------------------
	let opt = [
		['etherwake', '/usr/bin/etherwake', 'Wake-on-LAN'],
		['nlbwmon', '/usr/sbin/nlbwmon', 'Data used per device'],
		['curl', '/usr/bin/curl', 'Upload speed and bufferbloat upload test'],
		['openssl-util', '/usr/bin/openssl', 'Buttons and menu of a Discord bot'],
		['sqm-scripts', '/etc/init.d/sqm', 'Bufferbloat fix (SQM)'],
		['qrencode', '/usr/bin/qrencode', 'QR code for "doorman pair"'],
		['owut', '/usr/bin/owut', 'Firmware updates from the app'],
	];
	for (let o in opt) {
		if (has(o[1])) add('opt_' + o[0], 'ok', o[2], o[0] + ' installed');
		else if (sm.on && o[0] == 'nlbwmon') add('opt_' + o[0], 'info', o[2] + ': off in small-router mode', '', '');
		else add('opt_' + o[0], 'info', o[2] + ': not installed', 'Optional.', inst(o[0]));
	}

	// --- Doorman itself -----------------------------------------------------------
	if (installed) {
		let running = system('ps w | grep -q "[d]oorman watch"') == 0;
		add('service', running ? 'ok' : 'warn', running ? 'Doorman is running' : 'Doorman is installed but not running', '',
			running ? '' : '/etc/init.d/doorman enable && /etc/init.d/doorman start');
		let zone = ts_zone();
		add('zone', zone ? 'ok' : 'warn', zone ? 'Tailscale firewall zone' : 'Tailscale firewall zone missing',
			!zone ? '' : uc(zone.input ?? '') == 'ACCEPT' ? 'This zone lets the tailnet reach everything on the router.' :
			'Only what Doorman allows is reachable from the tailnet.',
			zone ? '' : 'Run the Doorman installer again.');
	}
	return out;
}

function summary(list) {
	let n = { ok: 0, warn: 0, fail: 0, info: 0 };
	for (let c in list) n[c.level]++;
	return n;
}

function board() {
	let b = json(sh('ubus call system board') || '{}') ?? {};
	return { model: b.model ?? sh('cat /tmp/sysinfo/model'), board: b.board_name ?? '' };
}

// Everything the app shows.
function result() {
	let list = checks();
	let n = summary(list);
	return {
		ok: n.fail == 0, counts: n, checks: list, small: small_mode(),
		router: board(), openwrt: release(),
		ram_kb: meminfo_kb('MemTotal'), flash_free_kb: free_flash_kb(),
	};
}

const ICON = { ok: '✅', warn: '⚠️ ', fail: '❌', info: 'ℹ️ ' };

function main(args) {
	let r = result();
	if ('--json' in args) {
		print(sprintf('%.J\n', r));
	} else if ('--report' in args) {
		// One row for docs/ROUTERS.md
		print(sprintf('| %s | %s | %s %s | %d MB | %s | %s |\n',
			r.router.model, r.openwrt.target, r.openwrt.version, r.openwrt.arch,
			r.ram_kb / 1024, r.ok ? 'works' : 'blocked: ' + join(', ', map(filter(r.checks, (c) => c.level == 'fail'), (c) => c.id)),
			r.small.on ? 'small mode' : ''));
	} else {
		print(sprintf('\nDoorman doctor: %s, OpenWrt %s\n\n', r.router.model, r.openwrt.version));
		for (let c in r.checks) {
			print(sprintf('%s %s%s\n', ICON[c.level], c.title, length(c.detail) ? ' (' + c.detail + ')' : ''));
			if (length(c.fix) && c.level != 'ok') print(sprintf('      fix: %s\n', c.fix));
		}
		print(sprintf('\n%s\n\n', r.ok
			? 'Result: this router can run Doorman.'
			: sprintf('Result: %d problem(s) to fix first (marked ❌).', r.counts.fail)));
	}
	return r.ok;
}

return { checks, result, main, small_mode, small_auto };
