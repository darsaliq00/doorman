// Doorman terminal: a root shell in the app, like the router's own console.
//
// Each time the app opens the terminal, the router starts a private ttyd
// (web terminal) for that one session: only on the address the app uses, with
// a new random password that the app passes along, and gone when the app
// disconnects (or after 30 minutes at most). Needs the permission 'terminal'.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PORT = 7682;
const PIDF = core.RUN + '/ttyd.pid';
const LOGF = core.RUN + '/ttyd.log';
const MAX_SECONDS = 1800;

function rand_hex(bytes) {
	return trim(core.sh(sprintf("head -c %d /dev/urandom | hexdump -v -e '1/1 \"%%02x\"'", bytes)));
}

function stop() {
	let pid = trim(fs.readfile(PIDF) ?? '');
	if (length(pid) && index(fs.readfile('/proc/' + pid + '/cmdline') ?? '', 'ttyd') >= 0)
		system('kill ' + pid + ' 2>/dev/null');
	// Also the session's 30-minute timer, and anything left from earlier ones.
	system(sprintf("for p in $(ps w | grep '[t]tyd -p %d' | awk '{print $1}'); do kill $p 2>/dev/null; done", PORT));
	fs.unlink(PIDF);
	return { ok: true };
}

// The tailscale firewall zone only lets in what Doorman allows.
function ensure_firewall() {
	let c = core.cursor();
	if (!c.get('firewall', 'tailscale') || c.get('firewall', 'doorman_term')) return;
	c.set('firewall', 'doorman_term', 'rule');
	c.set('firewall', 'doorman_term', 'name', 'Allow-Doorman-Terminal');
	c.set('firewall', 'doorman_term', 'src', 'tailscale');
	c.set('firewall', 'doorman_term', 'proto', 'tcp');
	c.set('firewall', 'doorman_term', 'dest_port', '' + PORT);
	c.set('firewall', 'doorman_term', 'target', 'ACCEPT');
	c.commit('firewall');
	system('/etc/init.d/firewall reload >/dev/null 2>&1');
}

// The network device holding addr (the address the app reached the router
// on): tailscale0 over the tailnet, br-lan at home.
function iface_for(addr) {
	if (!match(addr ?? '', /^[0-9.]+$/)) return null;
	for (let line in split(core.sh('ip -o -4 addr show'), '\n')) {
		let m = match(line, /^[0-9]+: ([^ ]+)[ \t]+inet ([0-9.]+)\//);
		if (m && m[2] == addr) return m[1];
	}
	return null;
}

function start(addr) {
	if (!fs.stat('/usr/bin/ttyd')) return { error: 'the terminal needs ttyd on the router', needs: 'ttyd' };
	let found = iface_for(addr);
	let dev = found ?? 'tailscale0';
	if (dev == 'tailscale0' && !length(trim(core.sh('tailscale ip -4 2>/dev/null | head -1'))))
		return { error: 'Tailscale is not up on the router' };
	stop();
	ensure_firewall();
	core.ensure_dir(core.RUN);
	let pass = rand_hex(16);
	// -o: one client, then exit. -W: writable. Bound to the address the app
	// uses only (the tailnet's, or the home network's), never the internet's.
	if (match(dev, /^(pppoe-|wan|wwan)/)) return { error: 'the terminal is not offered on the internet side' };
	// On the very address the app uses, not its interface's name. Given a
	// name, ttyd listens on one of its addresses only, which can be another
	// one, and since libwebsockets 4.4 (OpenWrt 25.12) it also ignores anyone
	// coming in another way: a phone on the home WiFi using the router's
	// tailnet address comes in through br-lan, not tailscale0.
	let cmd = sprintf('ttyd -p %d -i %s -c %s -W -o -w /root -t fontSize=14 -t titleFixed=Doorman-terminal /bin/ash -l',
		PORT, found ? addr : dev, core.shq('doorman:' + pass));
	system(sprintf('(%s >%s 2>&1 & p=$!; echo $p > %s; sleep %d; ' +
		'grep -q ttyd /proc/$p/cmdline 2>/dev/null && kill $p) >/dev/null 2>&1 </dev/null &',
		cmd, LOGF, PIDF, MAX_SECONDS));
	// Wait until it listens.
	let up = false;
	for (let i = 0; i < 20; i++) {
		up = !!match(core.sh('netstat -ltn'), regexp(':' + PORT + ' '));
		if (up) break;
		system('usleep 150000 2>/dev/null || sleep 1');
	}
	if (!up) {
		let why = trim(replace(fs.readfile(LOGF) ?? '', pass, '***'));
		stop();
		return { error: 'the terminal (ttyd) did not start: ' + (substr(why, -200) || 'it gave no reason') };
	}
	return { ok: true, port: PORT, auth: 'Basic ' + b64enc('doorman:' + pass) };
}

return { start, stop, PORT };
