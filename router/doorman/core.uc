// Doorman core: settings, events ("inform"), shell helpers and the
// apply-with-automatic-undo used for risky settings changes.
'use strict';

let fs = require('fs');
let uci = require('uci');

const RUN = '/tmp/doorman';
const EVENTS = RUN + '/events.json';
const SEQ = RUN + '/seq';
const RB = RUN + '/rollback';
const MAX_EVENTS = 300;
// Pinged to measure the internet. One alone isn't enough: some lines work
// fine but never get an answer from one of these.
const PING_TARGETS = ['1.1.1.1', '8.8.8.8'];

function cursor() { return uci.cursor(); }

function ensure_dir(d) {
	if (!fs.stat(d)) {
		let parts = split(d, '/'), p = '';
		for (let x in parts) {
			if (!length(x)) continue;
			p += '/' + x;
			if (!fs.stat(p)) fs.mkdir(p);
		}
	}
}

function now() { return time(); }

// Uptime with centisecond resolution, for measuring speeds.
function mono() {
	return +(split(fs.readfile('/proc/uptime') ?? '0', ' ')[0]);
}

function sh(cmd) {
	let p = fs.popen(cmd + ' 2>&1');
	if (!p) return '';
	let out = p.read('all') ?? '';
	p.close();
	return out;
}

// JSON state files are shared by several processes (the watch loop, the
// health loop, API requests). Reads never fail on a damaged file, and writes
// go to a file of their own first, then replace the old one in one step.
function parse_json(txt, fallback) {
	if (txt == null || !length(trim(txt))) return fallback;
	try {
		return json(txt) ?? fallback;
	} catch (e) {
		return fallback;
	}
}

function read_json(path, fallback) {
	let txt = fs.readfile(path);
	if (txt == null || !length(trim(txt))) return fallback;
	try {
		return json(txt) ?? fallback;
	} catch (e) {
		return fallback;
	}
}

let write_n = 0;
function write_json(path, data) {
	let tmp = sprintf('%s.%d-%d.tmp', path, int(mono() * 100) % 1000000, ++write_n);
	fs.writefile(tmp, sprintf('%J', data));
	fs.rename(tmp, path);
}

// The name of the firewall zone Tailscale is in, or null. It can be Doorman's
// own section or one made by hand, often without a section name (ts-zone.sh).
function ts_zone(c) {
	let found = null;
	let words = (v) => split(type(v) == 'array' ? join(' ', v) : '' + (v ?? ''), /\s+/);
	c.foreach('firewall', 'zone', (s) => {
		if (!s.name || found) return;
		if ('tailscale0' in words(s.device) || 'tailscale' in words(s.network) || s.name == 'tailscale') found = s;
	});
	return found?.name;
}

function shq(s) { return "'" + replace('' + s, /'/g, "'\\''") + "'"; }

// Ask several addresses at once, without waiting for one that hangs:
// { key: url } -> { key: the first 64 KB of the answer }. No answer, no key.
function fetch_all(urls, seconds) {
	let out = {}, all = keys(urls), dir = trim(sh('mktemp -d /tmp/dmget.XXXXXX'));
	if (!length(all) || !match(dir, /^\/tmp\/dmget\.[A-Za-z0-9]+$/s)) { if (match(dir, /^\/tmp\/dmget\./s)) fs.rmdir(dir); return out; }
	for (let i = 0; i < length(all); i += 24) {
		let cmd = 'cd ' + dir + ' || exit; ulimit -f 128; P=;';
		for (let k = i; k < min(i + 24, length(all)); k++)
			cmd += sprintf(' uclient-fetch -q -T %d -O %d %s >/dev/null 2>&1 </dev/null & P="$P $!";', seconds, k, shq(urls[all[k]]));
		// The timeout above starts again with every byte: this one doesn't.
		sh(cmd + sprintf(' ( sleep %d; kill $P ) >/dev/null 2>&1 </dev/null & W=$!; wait $P; kill $W', seconds + 2));
	}
	for (let k = 0; k < length(all); k++) {
		let txt = fs.readfile(dir + '/' + k);
		if (txt != null && length(txt)) out[all[k]] = txt;
		fs.unlink(dir + '/' + k);
	}
	fs.rmdir(dir);
	return out;
}

function settings() {
	let c = cursor();
	return {
		token: c.get('doorman', 'main', 'token') ?? '',
		enforce: c.get('doorman', 'main', 'enforce') == '1',
		lan: c.get('doorman', 'main', 'lan_device') ?? 'br-lan',
	};
}

// Small-router mode (see doctor.uc): fewer samples, shorter history, no
// heavy tests. Worked out once per process.
let small_cached = null;
function small() {
	if (small_cached == null) small_cached = require('doorman.doctor').small_mode().on;
	return small_cached;
}

function seq() { return +(trim(fs.readfile(SEQ) ?? '0')) || 0; }

function bump() {
	ensure_dir(RUN);
	let n = seq() + 1;
	fs.writefile(SEQ, '' + n);
	return n;
}

// Record an event the app shows and alerts on. kind: new_device, wan_down,
// wan_up, boot, isp_loss, isp_ok, applied, reverted, upgrade, ...
function event(kind, data) {
	ensure_dir(RUN);
	let list = read_json(EVENTS, []);
	let n = bump();
	push(list, { seq: n, time: now(), kind, data: data ?? {} });
	let keep = small() ? 100 : MAX_EVENTS;
	if (length(list) > keep) list = slice(list, -keep);
	write_json(EVENTS, list);
	// The system log is for more eyes than these.
	let quiet = kind in ['new_app', 'app_used', 'time_used', 'night_use', 'vpn_likely', 'weekly_report'];
	system(sprintf('logger -t doorman %s', shq(kind + (quiet ? '' : ' ' + sprintf('%J', data ?? {})))));
	return n;
}

function events(since) {
	let list = read_json(EVENTS, []);
	return filter(list, (e) => e.seq > (since ?? 0));
}

// Apply a change with automatic undo (like TR-069 / LuCI apply-rollback):
// config files are copied first, the change is committed and services are
// reloaded, and if the app doesn't call confirm() within `seconds`, the
// copies are put back. This protects against a change that cuts the router
// off (e.g. a wrong LAN address).
function arm_rollback(configs, seconds) {
	// Each change gets its own id, so a timer only undoes its own change.
	let secs = seconds ?? 90;
	let id = trim(sh("head -c 6 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'"));
	fs.writefile(RB + '/pending', '' + (now() + secs));
	fs.writefile(RB + '/id', id);
	system(sprintf("(sleep %d; [ \"$(cat %s/id 2>/dev/null)\" = %s ] && /usr/bin/doorman revert) >/dev/null 2>&1 </dev/null &", secs, RB, id));
	event('applied', { configs, confirm_within: secs });
	return { ok: true, confirm_within: secs };
}

function save_rollback(configs, services) {
	ensure_dir(RB);
	if (fs.stat(RB + '/pending'))
		return { error: 'another change is waiting for confirmation' };
	for (let c in configs)
		fs.writefile(RB + '/' + c, fs.readfile('/etc/config/' + c) ?? '');
	fs.writefile(RB + '/configs', join(' ', configs));
	// One command per line: commands contain spaces.
	fs.writefile(RB + '/services', join('\n', services));
	return null;
}

// answer_first: the services start a second later, so that the app gets its
// answer before the WiFi it came over restarts. Without it, a phone on that
// WiFi never learned that there was something to confirm.
function apply(configs, services, change, seconds, answer_first) {
	let busy = save_rollback(configs, services);
	if (busy) return busy;

	// The change edits this cursor; committing the same cursor writes the
	// files. Nothing is committed if the change reports an error.
	let c = cursor();
	let res = change(c);
	if (res?.error) {
		system('rm -rf ' + RB);
		return res;
	}
	for (let x in configs) c.commit(x);
	if (answer_first) {
		let r = arm_rollback(configs, seconds);
		system('(sleep 1; ' + join('; ', services) + ') >/dev/null 2>&1 </dev/null &');
		return r;
	}
	for (let s in services) system(s + ' >/dev/null 2>&1');
	return arm_rollback(configs, seconds);
}

function metrics() {
	let m = {};
	cursor().foreach('network', 'interface', (s) => { m[s['.name']] = +(s.metric ?? 0); });
	return m;
}

// Write older config files and reload what uses them.
// A second connection that gets the main one's metric back while it is up
// overwrites the main default route, and takes it along when it goes: no
// internet until the next dial. So it goes down before.
function put_back(files, services) {
	let before = metrics();
	for (let c in keys(files)) fs.writefile('/etc/config/' + c, files[c]);
	let after = metrics(), down = [];
	for (let n, m in after)
		if (n != 'wan' && n in before && before[n] != m && 'wan' in after && m == after.wan && match(n, /^[A-Za-z0-9_]+$/s)) push(down, n);
	for (let n in down) system('ubus call network.interface.' + n + ' down >/dev/null 2>&1');
	for (let s in services) if (length(s)) system(s + ' >/dev/null 2>&1');
	for (let n in down) system('(sleep 10; ubus call network.interface.' + n + ' up) >/dev/null 2>&1 </dev/null &');
}

// Put whole config files back (the undo of an earlier change), with the same
// automatic undo protection as apply().
function apply_files(files, services, seconds) {
	let configs = keys(files);
	let busy = save_rollback(configs, services);
	if (busy) return busy;
	put_back(files, services);
	return arm_rollback(configs, seconds);
}

function confirm() {
	if (!fs.stat(RB + '/pending')) return { ok: true, nothing: true };
	system('rm -rf ' + RB);
	event('confirmed', {});
	return { ok: true };
}

// quiet: it was this router's own try, so nobody has to hear about it.
function revert(quiet) {
	if (!fs.stat(RB + '/pending')) return false;
	let files = {};
	for (let c in split(trim(fs.readfile(RB + '/configs') ?? ''), ' '))
		if (length(c)) files[c] = fs.readfile(RB + '/' + c) ?? '';
	let services = split(trim(fs.readfile(RB + '/services') ?? ''), '\n');
	system('rm -rf ' + RB);
	put_back(files, services);
	event(quiet ? 'taken_back' : 'reverted', {});
	return true;
}

// Can the router make this kind of connection? OpenWrt is moving these scripts
// from shell (.sh) to ucode (.uc).
function has_proto(name) {
	return !!fs.stat('/lib/netifd/proto/' + name + '.sh') || !!fs.stat('/lib/netifd/proto/' + name + '.uc');
}

// Which change is waiting, to tell one's own from another.
function pending_id() {
	return fs.stat(RB + '/pending') ? trim(fs.readfile(RB + '/id') ?? '') : '';
}

function pending_change() {
	let t = +(trim(fs.readfile(RB + '/pending') ?? '0'));
	return t ? { revert_at: t } : null;
}

function pkg_installed(name) {
	if (fs.stat('/usr/bin/apk'))
		return system('apk info -e ' + shq(name) + ' >/dev/null 2>&1') == 0;
	return system('opkg list-installed ' + shq(name) + ' 2>/dev/null | grep -q .') == 0;
}

// Some firmware runs from RAM (an initramfs; some switches do) and keeps only
// /etc, /usr and a few other folders. The root is a tmpfs there: free space is
// that of /usr, and apk refuses package files unless told that this is fine.
function ram_root() { return !!match(fs.readfile('/proc/mounts') ?? '', /(^|\n)[^ ]+ \/ tmpfs /); }
function disk() { return ram_root() ? '/usr' : '/overlay'; }
function apk_file() { return 'apk add --allow-untrusted ' + (ram_root() ? '--force-non-repository ' : ''); }

// Install a package with whichever package manager the router has.
function pkg_install(name) {
	let cmd = fs.stat('/usr/bin/apk')
		? 'apk update >/dev/null 2>&1; apk add ' + shq(name)
		: 'opkg update >/dev/null 2>&1; opkg install ' + shq(name);
	let out = sh(cmd);
	return { ok: pkg_installed(name), output: substr(out, -600) };
}

return {
	RUN, PING_TARGETS, cursor, ensure_dir, now, mono, sh, shq, fetch_all, ts_zone, parse_json, read_json, write_json, settings, small, seq, bump, event,
	events, apply, apply_files, confirm, revert, pending_change, pending_id, has_proto, pkg_installed, pkg_install, disk, apk_file,
};
