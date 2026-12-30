// The programs on the router (OpenWrt calls them services): which ones run,
// which start with the router, and start, stop or restart them.
//
// What the router can't do without can only be restarted, and what only runs
// once at the start isn't shown at all.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = '/etc/init.d';

const HIDDEN = ['boot', 'done', 'umount', 'sysctl', 'sysfixtime', 'urandom_seed', 'urngd', 'ubihealthd', 'ucitrack', 'bootcount', 'fstab', 'gpio_switch', 'led', 'packet_steering', 'rcS', 'README', 'functions', 'ubus', 'openssl', 'mtdstat'];

// Only restart: without them there is no internet, no WiFi or no way back in.
const NEEDED = ['network', 'firewall', 'dnsmasq', 'odhcpd', 'wpad', 'hostapd', 'uhttpd', 'rpcd', 'doorman', 'log', 'system', 'cron', 'dropbear'];

const TEXT = {
	network: ['Network', 'Internet, LAN and WiFi. Restarting cuts everybody off for half a minute'],
	firewall: ['Firewall', 'Keeps the internet out and your devices apart'],
	dnsmasq: ['Addresses and names (dnsmasq)', 'Gives devices their addresses and looks up websites'],
	odhcpd: ['IPv6 addresses (odhcpd)', 'Gives devices their IPv6 addresses'],
	wpad: ['WiFi passwords (wpad)', 'Lets devices onto the WiFi. Restarting drops them for a moment'],
	uhttpd: ['Web server (uhttpd)', 'Carries Doorman and LuCI'],
	rpcd: ['LuCI helper (rpcd)', 'LuCI signs you in through it'],
	doorman: ['Doorman', 'The router side of this app'],
	log: ['System log', 'What the router writes down'],
	system: ['Name and time zone', 'The settings of the router itself'],
	cron: ['Scheduled jobs (cron)', 'Runs Doorman\'s schedules too'],
	dropbear: ['SSH (dropbear)', 'The way in for a terminal'],
	sysntpd: ['Clock (NTP)', 'Asks the internet what time it is'],
	adguardhome: ['AdGuard Home', 'Blocks ads'],
	tailscale: ['Tailscale', 'The way in from outside'],
	sqm: ['SQM', 'Keeps games and calls smooth while others download'],
	nlbwmon: ['Data counter (nlbwmon)', 'Counts data per device'],
	miniupnpd: ['UPnP', 'Lets games and consoles open ports'],
	minidlna: ['Media for the TV (DLNA)', 'Plays films from the USB drive'],
	ksmbd: ['File sharing (ksmbd)', 'Shares the USB drive'], samba4: ['File sharing (Samba)', 'Shares the USB drive'],
	usteer: ['WiFi steering (usteer)', 'Moves devices to the better radio'],
	collectd: ['Statistics (collectd)', 'Collects the graphs in LuCI'], luci_statistics: ['Statistics in LuCI', 'Draws the graphs'],
	ddns: ['Dynamic DNS', 'Keeps your home\'s name up to date'], ttyd: ['Terminal in the browser (ttyd)', 'A terminal on a web page'],
	banip: ['banIP', 'Blocks addresses with a bad name'], irqbalance: ['Processor balance (irqbalance)', 'Spreads the work over the cores'],
	watchcat: ['Watchcat', 'Restarts something when the internet is gone'], vnstat: ['Traffic totals (vnStat)', 'Counts data per connection'],
	pbr: ['Routing by rule (pbr)', 'Sends some traffic another way'], etherwake: ['Wake on LAN', 'Starts computers over the network'],
};

// What else stops with it. Asked before.
const WARN = {
	tailscale: 'If this phone reaches the router through Tailscale, you are cut off until somebody starts it again at home.',
	adguardhome: 'If AdGuard Home looks up the names of websites here, no website opens until it runs again.',
	'https-dns-proxy': 'If it looks up the names of websites here, no website opens until it runs again.',
	sysntpd: 'The clock slowly goes wrong, and schedules with it.',
};

function known(name) {
	return match('' + (name ?? ''), /^[A-Za-z0-9_][A-Za-z0-9_.-]{0,60}$/s) && !(name in HIDDEN) && fs.stat(DIR + '/' + name)?.type == 'file';
}

// Running, from what procd says: true, false, or null when it doesn't watch it.
function running(s) {
	if (!s?.instances || !length(s.instances)) return null;
	for (let n, i in s.instances) if (i.running) return true;
	return false;
}

function list() {
	let all = core.parse_json(core.sh('ubus call service list 2>/dev/null'), {}), starts = {}, out = [];
	for (let f in fs.lsdir('/etc/rc.d') ?? []) { let m = match(f, /^S[0-9]+(.+)$/s); if (m) starts[m[1]] = true; }
	for (let n in fs.lsdir(DIR) ?? []) {
		if (!known(n)) continue;
		push(out, { id: n, title: TEXT[n]?.[0] ?? n, text: TEXT[n]?.[1] ?? null, running: running(all[n]), start: !!starts[n], needed: n in NEEDED, warn: WARN[n] ?? null });
	}
	sort(out, (a, b) => lc(a.title) < lc(b.title) ? -1 : 1);
	return { services: out };
}

const ACTIONS = ['start', 'stop', 'restart', 'enable', 'disable'];

function act(name, what) {
	if (!known(name)) return { error: 'no such program' };
	if (!(what in ACTIONS)) return { error: 'unknown action' };
	if (name in NEEDED && what != 'restart') return { error: 'the router needs this one: it can only be restarted' };
	let cmd = DIR + '/' + core.shq(name) + ' ' + what;
	// These carry the answer to the app, so they go after it.
	if (name in NEEDED || (name == 'tailscale' && what in ['stop', 'restart'])) {
		system('(sleep 2; ' + cmd + ') >/dev/null 2>&1 </dev/null &');
		core.event('service', { name, action: what });
		return { ok: true, later: true };
	}
	// Some never come back from it: not longer than half a minute.
	let rc = system(sprintf('%s >/dev/null 2>&1 </dev/null & p=$!; i=0; while kill -0 $p 2>/dev/null; do i=$((i+1)); [ $i -gt 30 ] && { kill $p; exit 99; }; sleep 1; done; wait $p', cmd));
	core.event('service', { name, action: what });
	if (rc == 99) return { error: 'it did not answer within half a minute' };
	if (what in ['start', 'restart', 'stop']) {
		sleep(1000);
		let s = filter(list().services, (x) => x.id == name)[0];
		if (what != 'stop' && s?.running === false) return { error: 'it stopped again right away. The system log says why' };
		return { ok: true, running: s?.running ?? null };
	}
	return { ok: true };
}

return { list, act };
