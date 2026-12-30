// Doorman downloads: the router fetches a file from the internet and puts it
// on a USB drive, in the folder Downloads, one after another. The phone can be
// off or gone meanwhile.
//
// A file is called ....part until it is complete. Nothing is ever replaced: a
// second one with the same name gets a number. The link is forgotten as soon
// as the file is there, because it can hold a password.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = '/etc/doorman/loads.json', PID = core.RUN + '/loads.pid', ERR = core.RUN + '/loads.err';
const KEEP = 30, WAITING = 20, SPARE = 50 * 1024;       // KB that stay free

function load() { let l = core.read_json(FILE, null); return type(l) == 'array' ? l : []; }
function save(l) { core.ensure_dir('/etc/doorman'); core.ensure_dir(core.RUN); core.write_json(FILE, l); fs.chmod(FILE, 0600); }
function change(id, f) { let l = load(); for (let x in l) if (x.id == id) for (let k, v in f) { if (v == null) delete x[k]; else x[k] = v; } save(l); }
function one(id) { return filter(load(), (x) => x.id == +id)[0]; }

function drive(path) {
	for (let d in require('doorman.usb').drives()) if (d.path == path) return d;
	return null;
}

function good_url(u) { return type(u) == 'string' && length(u) <= 2000 && !!match(u, /^https?:\/\/[^][:space:][:cntrl:]"'<>\\^`{|}[]+$/is); }

// A name that is safe on every kind of drive.
function safe(n) {
	n = replace('' + (n ?? ''), /[[:cntrl:]\/\\:*?"<>|]+/gs, '_');
	n = trim(replace(n, /^\.+/s, ''));
	if (length(n) > 120) { let e = match(n, /\.[A-Za-z0-9]{1,8}$/s); n = substr(n, 0, 110) + (e ? e[0] : ''); }
	return length(n) ? n : null;
}
function name_of(url) {
	let p = replace(replace(url, /[?#].*$/s, ''), /^https?:\/\/[^\/]*/is, '');
	p = replace(replace(p, /^.*\//s, ''), /%([0-9A-Fa-f]{2})/g, (m, h) => chr(hex(h)));
	return safe(p);
}
function host_of(url) { return replace(replace(replace(url, /^https?:\/\//is, ''), /[\/?#].*$/s, ''), /^.*@/s, ''); }

// The first name that is free in a folder.
function free_name(dir, n) {
	let m = match(n, /^(.+)(\.[A-Za-z0-9]{1,8})$/s), a = m ? m[1] : n, b = m ? m[2] : '';
	for (let i = 1; i < 500; i++) {
		let t = i == 1 ? n : sprintf('%s (%d)%s', a, i, b);
		if (!fs.lstat(dir + '/' + t) && !fs.lstat(dir + '/' + t + '.part')) return t;
	}
	return null;
}

function running() { let p = trim(fs.readfile(PID) ?? ''); return match(p, /^[0-9]+$/s) && index(fs.readfile('/proc/' + p + '/cmdline') ?? '', 'loads-run') >= 0 ? +p : 0; }

function start() {
	if (running()) return;
	core.ensure_dir(core.RUN);
	system('/usr/bin/doorman loads-run >/dev/null 2>&1 </dev/null &');
}

function status() {
	let u = require('doorman.usb').status();
	return {
		support: u.support, ports: u.ports,
		drives: map(filter(u.drives, (d) => !d.read_only), (d) => ({ path: d.path, free_kb: d.free_kb, size_kb: d.size_kb, shared: d.shared })),
		list: map(reverse(load()), (x) => ({ id: x.id, name: x.name, from: x.from, path: x.path, state: x.state, error: x.error ?? null, total: x.total ?? null, time: x.time,
			size: x.state == 'running' ? (fs.stat(x.path + '/Downloads/' + x.name + '.part')?.size ?? 0) : (x.size ?? null) })),
	};
}

function add(b) {
	let url = trim('' + (b.url ?? ''));
	if (!good_url(url)) return { error: 'give a whole link that starts with http:// or https://' };
	let name = length(trim('' + (b.name ?? ''))) ? safe(b.name) : name_of(url);
	if (!name) return { error: 'give the file a name', need: 'name' };
	let d = drive(b.path);
	if (!d) return { error: 'that drive is not plugged in' };
	if (d.read_only) return { error: 'that drive can only be read' };
	let l = load(), id = 1;
	if (length(filter(l, (x) => x.state in ['waiting', 'running'])) >= WAITING) return { error: 'too many are waiting already' };
	for (let x in l) id = max(id, x.id + 1);
	push(l, { id, url, name, from: host_of(url), path: d.path, state: 'waiting', time: core.now() });
	while (length(l) > KEEP) { let i = 0; while (i < length(l) && l[i].state in ['waiting', 'running']) i++; if (i >= length(l)) break; splice(l, i, 1); }
	save(l); start();
	return { ok: true, id, name };
}

// Stop one that runs or waits; the unfinished file goes.
function stop(id) {
	let x = one(id);
	if (!x) return { error: 'no such download' };
	if (x.state in ['waiting', 'running']) change(x.id, { state: 'stopped', url: null });
	return { ok: true, name: x.name };
}

// Take it off the list. The finished file stays on the drive.
function del(id) {
	let x = one(id);
	if (!x) return { error: 'no such download' };
	if (x.state == 'running') return { error: 'stop it first' };
	save(filter(load(), (y) => y.id != x.id));
	return { ok: true, name: x.name };
}

// Why it failed, in words.
function reason(code, err) {
	let m = match(err ?? '', /HTTP error ([0-9]+)/s);
	if (m) return m[1] in ['404', '410'] ? 'the file is not there any more (' + m[1] + ')' : m[1] in ['401', '403'] ? 'the website wants a login for this (' + m[1] + ')' : 'the website answered with error ' + m[1];
	if (code == 5 || index(err ?? '', 'SSL') >= 0) return 'the website has no valid certificate';
	if (code == 4) return 'the website could not be reached';
	return 'the connection broke off';
}

// How big it will be, from the program's progress line: "name  12% |***   | 1234  0:00:10 ETA".
// A whole percent is rough at the start: { total, percent }.
function total_of(err) {
	let all = split(replace(err ?? '', /\r/g, '\n'), '\n');
	for (let i = length(all) - 1; i >= 0; i--) {
		let m = match(all[i], /([0-9]{1,3})% \|[^|]*\| *([0-9]+)([kMGT]?)/s);
		if (!m || +m[1] < 1) continue;
		let n = +m[2] * ({ k: 1024, M: 1048576, G: 1073741824, T: 1099511627776 }[m[3]] ?? 1);
		return { percent: +m[1], total: int(n * 100 / +m[1]) };
	}
	return null;
}

function fetch(x) {
	let d = drive(x.path), dir = x.path + '/Downloads';
	if (!d) return { state: 'failed', error: 'the drive is not plugged in' };
	fs.mkdir(dir, 0777);
	// Not through a link to somewhere else on the router.
	if (fs.lstat(dir)?.type != 'directory') return { state: 'failed', error: 'there is no folder Downloads on the drive' };
	let name = free_name(dir, x.name);
	if (!name) return { state: 'failed', error: 'too many files have this name' };
	change(x.id, { state: 'running', name });
	let part = dir + '/' + name + '.part';
	fs.unlink(ERR);
	let pid = trim(core.sh(sprintf('umask 0111; uclient-fetch -T 30 -O %s %s 2>%s >/dev/null </dev/null & p=$!; echo $p', core.shq(part), core.shq(x.url), ERR)));
	let end = null, sure = 0;
	while (true) {
		system('sleep 2');
		let alive = !!fs.stat('/proc/' + pid) && index(fs.readfile('/proc/' + pid + '/cmdline') ?? '', 'uclient-fetch') >= 0;
		let size = fs.stat(part)?.size ?? 0, err = fs.readfile(ERR) ?? '';
		if (!alive) {
			if (index(err, 'Download completed') >= 0 && size > 0) {
				fs.rename(part, dir + '/' + name);
				return { state: 'done', size };
			}
			end = { state: 'failed', error: reason(match(err, /HTTP error/s) ? 8 : index(err, 'SSL') >= 0 ? 5 : index(err, 'Failed to') >= 0 || index(err, 'Connection error') >= 0 ? 4 : 1, err) };
			break;
		}
		let now = one(x.id), at = drive(x.path);
		if (!now || now.state != 'running') { end = { state: 'stopped' }; break; }
		if (!at) { end = { state: 'failed', error: 'the drive was taken out' }; break; }
		if (at.free_kb != null && at.free_kb < SPARE) { end = { state: 'failed', error: 'the drive is full' }; break; }
		let t = total_of(err);
		if (t && (!sure || t.percent >= sure * 2)) { sure = t.percent; change(x.id, { total: t.total }); }
		// The progress lines add up: only the last one counts.
		if (length(err) > 65536) fs.writefile(ERR, substr(err, -300));
	}
	system('kill ' + pid + ' 2>/dev/null');
	fs.unlink(part);
	return end;
}

// The process that works through the list: doorman loads-run.
function run() {
	if (running()) return;
	core.ensure_dir(core.RUN);
	fs.writefile(PID, trim(fs.readlink('/proc/self') ?? '') + '\n');
	while (true) {
		let x = filter(load(), (y) => y.state in ['waiting', 'running'] && y.url)[0];
		if (!x) break;
		let r = fetch(x);
		change(x.id, { ...r, url: null });
		if (r.state != 'stopped') core.event('download', { name: one(x.id)?.name ?? x.name, ok: r.state == 'done', error: r.error });
		core.bump();
	}
	fs.unlink(PID); fs.unlink(ERR);
}

// Called by the watcher: goes on after a restart of the router.
function tick() {
	if (!fs.stat(FILE) || running()) return;
	if (length(filter(load(), (x) => x.state in ['waiting', 'running']))) start();
}

return { good_url, safe, name_of, host_of, free_name, total_of, reason, status, add, stop, del, run, tick };
