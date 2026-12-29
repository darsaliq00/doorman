// Doorman terminal: a root shell in the app, like the router's own console.
//
// Each time the app opens the terminal, the router starts a private SSH server
// for that one session: only on the address the app uses, open only to a key
// the app made for this session, and gone when the app disconnects (or after
// 30 minutes at most). It is the router's own dropbear, so nothing has to be
// installed. Needs the permission 'terminal'.
//
// dropbear can do that since 2025.87 (OpenWrt 25.12). On older routers, and
// for apps that send no key, it is ttyd (a web terminal) with a new random
// password.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PORT = 7682;
const PIDF = core.RUN + '/ttyd.pid';
const LOGF = core.RUN + '/ttyd.log';
const MAX_SECONDS = 1800;
const LOGIN_SECONDS = 30;        // to log in, before the SSH server goes again
// dropbear refuses keys below a folder anyone can write to, like /tmp. This is
// in RAM too, and only root writes there.
const SSHDIR = '/dev/doorman-ssh';
const DROPBEAR = '/usr/sbin/dropbear';

function rand_hex(bytes) {
	return trim(core.sh(sprintf("head -c %d /dev/urandom | hexdump -v -e '1/1 \"%%02x\"'", bytes)));
}

function stop() {
	// A terminal over SSH: the server, its session and the script that watches it.
	system(sprintf("for p in $(ps w | grep '[d]ropbear -F .*:%d ' | awk '{print $1}'); do kill $p 2>/dev/null; done; rm -rf %s", PORT, SSHDIR));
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
	if (!match(addr ?? '', /^[0-9.]+$/s)) return null;
	for (let line in split(core.sh('ip -o -4 addr show'), '\n')) {
		let m = match(line, /^[0-9]+: ([^ ]+)[ \t]+inet ([0-9.]+)\//);
		if (m && m[2] == addr) return m[1];
	}
	return null;
}

// Wait until something listens on the terminal's port.
function listening() {
	for (let i = 0; i < 20; i++) {
		if (match(core.sh('netstat -ltn'), regexp(':' + PORT + ' '))) return true;
		sleep(150);
	}
	return false;
}

function have_ssh() {
	return !!fs.stat(DROPBEAR) && system(DROPBEAR + " -h 2>&1 | grep -q '^-D'") == 0;
}

// key: the public key the app made for this session.
function start_ssh(addr, key) {
	stop();
	ensure_firewall();
	core.ensure_dir(core.RUN);
	system(sprintf('umask 077; mkdir -p %s', SSHDIR));
	fs.writefile(SSHDIR + '/authorized_keys', key + '\n');
	fs.chmod(SSHDIR + '/authorized_keys', 0600);
	// The router's own host keys: the app is told which ones to expect.
	let files = filter(map(['ed25519', 'ecdsa', 'rsa'], (t) => sprintf('/etc/dropbear/dropbear_%s_host_key', t)), (f) => fs.stat(f)?.size > 0);
	if (!length(files)) {
		system(sprintf('dropbearkey -t ed25519 -f %s/host >/dev/null 2>&1', SSHDIR));
		files = [SSHDIR + '/host'];
	}
	let hostkeys = [];
	for (let f in files) {
		let m = match(core.sh('dropbearkey -y -f ' + f + ' 2>/dev/null'), /(ssh-ed25519|ecdsa-sha2-nistp[0-9]+|ssh-rsa) [A-Za-z0-9+\/=]+/);
		if (m) push(hostkeys, m[0]);
	}
	if (!length(hostkeys)) { stop(); return { error: 'the router\'s SSH keys could not be read' }; }
	// -s: no passwords. -j -k: no forwarding. The key works for one login, and
	// the server goes when that session ends.
	let cmd = sprintf('%s -F -E -s -j -k -M %d -p %s:%d -D %s %s', DROPBEAR, MAX_SECONDS, addr, PORT, SSHDIR, join(' ', map(files, (f) => '-r ' + f)));
	system(sprintf('(rm -f %s; %s >%s 2>&1 & p=$!; echo $p >%s/run; i=0; in=0; while kill -0 $p 2>/dev/null; do ' +
		'if [ $in = 0 ] && grep -q "auth succeeded" %s; then in=1; rm -f %s/authorized_keys; fi; ' +
		'[ $in = 1 ] && grep -q "Exit (root)" %s && break; ' +
		'[ $in = 0 ] && [ $i -ge %d ] && break; [ $i -ge %d ] && break; i=$((i+1)); sleep 1; done; ' +
		'kill $p 2>/dev/null; [ "$(cat %s/run 2>/dev/null)" = $p ] && rm -rf %s) >/dev/null 2>&1 </dev/null &',
		LOGF, cmd, LOGF, SSHDIR, LOGF, SSHDIR, LOGF, LOGIN_SECONDS, MAX_SECONDS + 5, SSHDIR, SSHDIR));
	if (!listening()) {
		let why = trim(fs.readfile(LOGF) ?? '');
		stop();
		return { error: 'the terminal did not start: ' + (substr(why, -200) || 'it gave no reason') };
	}
	return { ok: true, ssh: true, port: PORT, user: 'root', hostkeys };
}

// key: a public SSH key for this session, from apps that can use one.
function start(addr, key) {
	let ssh = type(key) == 'string' && !!match(key, /^(ecdsa-sha2-nistp256|ssh-ed25519) [A-Za-z0-9+\/]{60,200}={0,2}$/s) && have_ssh();
	if (!ssh && !fs.stat('/usr/bin/ttyd')) return { error: 'the terminal needs ttyd on the router', needs: 'ttyd' };
	let found = iface_for(addr);
	let dev = found ?? 'tailscale0';
	if (dev == 'tailscale0' && !length(trim(core.sh('tailscale ip -4 2>/dev/null | head -1'))))
		return { error: 'Tailscale is not up on the router' };
	if (ssh) {
		if (match(dev, /^(pppoe-|wan|wwan)/)) return { error: 'the terminal is not offered on the internet side' };
		return start_ssh(found ? addr : trim(core.sh('tailscale ip -4 2>/dev/null | head -1')), key);
	}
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
	if (!listening()) {
		let why = trim(replace(fs.readfile(LOGF) ?? '', pass, '***'));
		stop();
		return { error: 'the terminal (ttyd) did not start: ' + (substr(why, -200) || 'it gave no reason') };
	}
	return { ok: true, port: PORT, auth: 'Basic ' + b64enc('doorman:' + pass) };
}

return { start, stop, have_ssh, PORT };
