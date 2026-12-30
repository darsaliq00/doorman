// Doorman USB: drives plugged into the router, shared on the home network
// (ksmbd, Windows/Mac/phone file sharing) and to TVs (minidlna). The packages
// are installed from the app through the package queue; this module only
// reports what's there and turns sharing on or off for a drive.
'use strict';

import * as fs from 'fs';
let core = require('doorman.core');

function have(p) { return !!fs.stat(p); }

// Drives on USB: /dev/sdXN mounted somewhere (internal eMMC is mmcblk, so it
// never shows up here).
function drives() {
	let out = [];
	for (let l in split(fs.readfile('/proc/mounts') ?? '', '\n')) {
		let m = match(l, /^(\/dev\/sd[a-z][0-9]*) (\S+) (\S+) (\S+)/);
		if (!m) continue;
		let path = replace(m[2], /\\040/g, ' ');
		let df = match(core.sh(sprintf('df -k %s 2>/dev/null | tail -1', core.shq(path))), /\s([0-9]+)\s+([0-9]+)\s+([0-9]+)\s+[0-9]+%/);
		push(out, { dev: m[1], path, fs: m[3], read_only: !!match(m[4], /(^|,)ro(,|$)/),
			size_kb: df ? +df[1] : null, free_kb: df ? +df[3] : null });
	}
	return out;
}

// The ksmbd share for a path: our own section, or one the owner made.
function smb_share(c, path) {
	let found = null;
	c.foreach('ksmbd', 'share', (s) => { if (!found && s.path == path) found = s; });
	return found;
}

function dlna_dirs(c) {
	let d = c.get('minidlna', 'config', 'media_dir') ?? [];
	return type(d) == 'array' ? d : [d];
}
function dlna_has(c, path) {
	for (let d in dlna_dirs(c)) if (replace(d, /^[AVP],/, '') == path) return true;
	return false;
}

function status() {
	let c = core.cursor();
	let smb = have('/etc/init.d/ksmbd'), dlna = have('/etc/init.d/minidlna');
	let dlna_on = dlna && c.get('minidlna', 'config', 'enabled') == '1';
	let list = map(drives(), (d) => {
		let s = smb ? smb_share(c, d.path) : null;
		return { ...d, shared: !!s, share_name: s?.name ?? null, own: !!match(s?.['.name'] ?? '', /^doorman_/),
			tv: dlna_on && dlna_has(c, d.path) };
	});
	return {
		ports: have('/sys/bus/usb/devices/usb1'),
		support: have('/sbin/block') && system('grep -q usb_storage /proc/modules 2>/dev/null || [ -d /sys/module/usb_storage ]') == 0,
		drives: list,
		smb: { installed: smb, running: smb && system('pgrep -x ksmbd.mountd >/dev/null 2>&1') == 0 },
		dlna: { installed: dlna, on: dlna_on, name: c.get('minidlna', 'config', 'friendly_name') ?? null },
	};
}

function find_drive(path) {
	for (let d in drives()) if (d.path == path) return d;
	return null;
}

// File sharing for one drive. Turning it off removes only Doorman's own share.
function share(path, on) {
	if (!have('/etc/init.d/ksmbd')) return { error: 'file sharing (ksmbd-server) is not installed', need: 'ksmbd-server' };
	if (!find_drive(path)) return { error: 'that drive is not plugged in' };
	let c = core.cursor();
	let s = smb_share(c, path);
	if (on) {
		if (!s) {
			let id = 'doorman_' + replace(path, /[^A-Za-z0-9]/g, '_');
			c.set('ksmbd', id, 'share');
			c.set('ksmbd', id, 'name', replace(path, /^.*\//, '') || 'usb');
			c.set('ksmbd', id, 'path', path);
			c.set('ksmbd', id, 'read_only', 'no');
			c.set('ksmbd', id, 'guest_ok', 'yes');
			c.set('ksmbd', id, 'create_mask', '0666');
			c.set('ksmbd', id, 'dir_mask', '0777');
		}
		// Home network only.
		let g = null;
		c.foreach('ksmbd', 'globals', (x) => { g ??= x['.name']; });
		if (!g) g = c.add('ksmbd', 'globals');
		c.set('ksmbd', g, 'interface', 'lan');
	} else {
		if (!s) return { ok: true };
		if (!match(s['.name'], /^doorman_/)) return { error: 'this share was set up outside Doorman; change it in LuCI (Services > Network Shares)' };
		c.delete('ksmbd', s['.name']);
	}
	c.commit('ksmbd');
	system('/etc/init.d/ksmbd enable >/dev/null 2>&1; /etc/init.d/ksmbd restart >/dev/null 2>&1');
	core.bump();
	return { ok: true, name: on ? (smb_share(core.cursor(), path)?.name ?? null) : null };
}

// Media for TVs (DLNA) from one drive.
function tv(path, on) {
	if (!have('/etc/init.d/minidlna')) return { error: 'media sharing (minidlna) is not installed', need: 'minidlna' };
	if (on && !find_drive(path)) return { error: 'that drive is not plugged in' };
	let c = core.cursor();
	let dirs = filter(dlna_dirs(c), (d) => replace(d, /^[AVP],/, '') != path);
	if (on) push(dirs, path);
	c.set('minidlna', 'config', 'media_dir', dirs);
	c.set('minidlna', 'config', 'enabled', length(dirs) ? '1' : '0');
	c.set('minidlna', 'config', 'interface', 'br-lan');
	if (!c.get('minidlna', 'config', 'friendly_name'))
		c.set('minidlna', 'config', 'friendly_name', require('doorman.users').router_name() ?? 'Router');
	c.commit('minidlna');
	system(length(dirs) ? '/etc/init.d/minidlna enable >/dev/null 2>&1; /etc/init.d/minidlna restart >/dev/null 2>&1'
		: '/etc/init.d/minidlna stop >/dev/null 2>&1; /etc/init.d/minidlna disable >/dev/null 2>&1');
	core.bump();
	return { ok: true };
}

return { drives, status, share, tv };
