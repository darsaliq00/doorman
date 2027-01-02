// Doorman WiFi copy: the same WiFi names and passwords on every router at home.
//
// An access point in another room works as one WiFi with the main router only
// while both have the same name and password. The app reads them from the main
// router (profile) and hands them to each access point (adopt), after every
// change. Guest WiFi stays on the main router: an access point has no guest
// network of its own.
//
// The access point checks by itself that its WiFi came back, and undoes the
// change when it didn't (doorman wifi-copy-check).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const STATE = core.RUN + '/wificopy.json';
const SEC = 'wificopy';

// A fingerprint of WiFi settings, to see whether two routers have the same.
// Mixed with this router's own secret, so it gives nothing away.
function stamp(c, networks, people) {
	let secret = c.get('doorman', 'main', 'token') ?? '';
	if (!length(secret)) return '';
	core.ensure_dir(core.RUN);
	let f = core.RUN + '/.stamp';
	fs.writefile(f, '');
	fs.chmod(f, 0600);
	fs.writefile(f, sprintf('%s\n%J\n%J\n', secret, networks, people));
	let r = substr(split(trim(core.sh('sha256sum ' + f)), ' ')[0] ?? '', 0, 16);
	fs.unlink(f);
	return r;
}

// The home WiFi of each band: the first one on each radio. radio: whether to
// say which section it is.
function home(c, radio) {
	let bands = {}, seen = {}, out = [];
	c.foreach('wireless', 'wifi-device', (r) => { if (r.disabled != '1') bands[r['.name']] = r.band ?? (r.hwmode == '11a' ? '5g' : '2g'); });
	c.foreach('wireless', 'wifi-iface', (s) => {
		let nets = type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ');
		if ((s.mode ?? 'ap') != 'ap' || !('lan' in nets) || !bands[s.device] || seen[s.device]) return;
		seen[s.device] = true;
		let x = { band: bands[s.device], ssid: s.ssid ?? '', key: s.key ?? '', encryption: s.encryption ?? 'none', hidden: s.hidden == '1' };
		if (radio) { x.id = s['.name']; x.enabled = s.disabled != '1'; }
		else if (s.disabled == '1') return;
		push(out, x);
	});
	return out;
}

function people_of(c) {
	let W = require('doorman.wifikeys');
	return W.is_on(c, 'home') ? map(W.keys_of(c, 'home'), (k) => ({ id: k.id, name: k.name, key: k.key, made: k.made, ...(length(k.band) ? { band: k.band } : {}) })) : null;
}

function enterprise(x) { return !!match(x.encryption, /^wpa/); }

// What another router needs to have the same WiFi. people: null when the home
// WiFi has one password for everyone.
function profile() {
	let c = core.cursor(), all = home(c), nets = filter(all, (x) => !enterprise(x)), by = {}, list = [];
	// Two radios on one band: the first counts.
	for (let x in nets) if (!by[x.band]) { by[x.band] = true; push(list, x); }
	let people = people_of(c);
	return { networks: list, people, stamp: stamp(c, list, people), skipped: map(filter(all, enterprise), (x) => x.ssid) };
}

function now_stamp() { let p = profile(); return length(p.networks) ? p.stamp : ''; }

function has_sae() { return system('hostapd -vsae >/dev/null 2>&1') == 0; }

// Is what the other router sent usable? An error text or null.
function check(f) {
	let W = require('doorman.wifi');
	if (type(f?.networks) != 'array' || !length(f.networks) || length(f.networks) > 8) return 'no WiFi settings to copy';
	for (let x in f.networks) {
		if (type(x) != 'object' || !(x.band in ['2g', '5g', '6g']) || type(x.ssid) != 'string' || !W.valid_ssid(x.ssid)) return 'bad WiFi name';
		if (type(x.encryption) != 'string' || !match(x.encryption, /^(none|owe|psk|psk2|psk-mixed|sae|sae-mixed)(\+(ccmp|gcmp|tkip|aes))*$/s)) return 'this kind of WiFi security can\'t be copied';
		if (!match(x.encryption, /^(none|owe)/) && (type(x.key) != 'string' || !W.valid_key(x.key))) return 'bad WiFi password';
	}
	if (f.people == null) return null;
	if (type(f.people) != 'array' || length(f.people) > 40) return 'bad list of people';
	for (let p in f.people)
		if (type(p) != 'object' || !match('' + p.id, /^k_[0-9a-f]{8}$/s) || type(p.key) != 'string' || !W.valid_key(p.key) || !(p.band == null || p.band in ['2g', '5g'])) return 'bad list of people';
	return null;
}

// Take over the WiFi of the main router. f: { networks, people, stamp, from }.
function adopt(f) {
	let e = check(f), K = require('doorman.wifikeys');
	if (e) return { error: e };
	let c = core.cursor(), mine = home(c, true), skipped = [], sae = has_sae(), jobs = [];
	if (!length(mine)) return { error: 'this router has no home WiFi that is turned on' };
	for (let m in mine) {
		let x = filter(f.networks, (n) => n.band == m.band)[0];
		if (!x) { push(skipped, { band: m.band, why: 'the main router has no WiFi on this band' }); continue; }
		if (enterprise(m)) { push(skipped, { band: m.band, why: 'uses a login server' }); continue; }
		let enc = x.encryption;
		if (match(enc, /^sae/) && !sae) {
			// WPA3 only would become weaker here: better not at all.
			if (!match(enc, /^sae-mixed/)) { push(skipped, { band: m.band, why: 'this router\'s WiFi can\'t do WPA3' }); continue; }
			enc = 'psk2';
		}
		push(jobs, { id: m.id, ssid: x.ssid, key: x.key ?? '', encryption: enc, hidden: !!x.hidden,
			same: m.ssid === x.ssid && m.key === (x.key ?? '') && m.encryption === enc && m.hidden == !!x.hidden });
	}
	if (!length(jobs)) return { error: 'nothing to copy: ' + skipped[0].why, skipped };

	let before = K.keys_of(c, 'home'), was_on = K.is_on(c, 'home'), on = f.people != null;
	let gone = map(filter(before, (k) => !length(filter(f.people ?? [], (p) => p.id == k.id && p.key == k.key && (p.band ?? '') == k.band))), (k) => k.id);
	let change = (c) => {
		for (let j in jobs) {
			c.set('wireless', j.id, 'ssid', j.ssid);
			c.set('wireless', j.id, 'encryption', j.encryption);
			if (match(j.encryption, /^(none|owe)/)) c.delete('wireless', j.id, 'key'); else c.set('wireless', j.id, 'key', j.key);
			if (j.hidden || c.get('wireless', j.id, 'hidden') != null) c.set('wireless', j.id, 'hidden', j.hidden ? '1' : '0');
		}
		for (let k in before) c.delete('doorman', k.id);
		if (on || was_on) {
			c.set('doorman', 'wifikeys', 'wifikeys');
			c.set('doorman', 'wifikeys', 'home', on ? '1' : '0');
		}
		for (let p in f.people ?? []) {
			c.set('doorman', p.id, 'wifikey');
			c.set('doorman', p.id, 'net', 'home');
			c.set('doorman', p.id, 'name', substr(trim(replace('' + (p.name ?? ''), /[[:cntrl:]]+/g, ' ')), 0, 30));
			c.set('doorman', p.id, 'key', p.key);
			c.set('doorman', p.id, 'made', '' + int(p.made ?? 0));
			if (p.band) c.set('doorman', p.id, 'band', p.band);
		}
		K.fit(c);
		c.set('doorman', SEC, SEC);
		c.set('doorman', SEC, 'stamp', substr(replace('' + (f.stamp ?? ''), /[^0-9a-f]/g, ''), 0, 16));
		c.set('doorman', SEC, 'from', substr(trim(replace('' + (f.from ?? ''), /[[:cntrl:]]+/g, ' ')), 0, 40));
		c.set('doorman', SEC, 'at', '' + core.now());
		K.write_files(c);
	};

	// Only people changed: nothing has to restart.
	if (was_on == on && !length(filter(jobs, (j) => !j.same))) {
		change(c);
		c.commit('wireless');
		c.commit('doorman');
		if (on) K.take_over();
		if (length(gone)) K.kick(c, 'home', gone);
		c = core.cursor();
		c.set('doorman', SEC, 'mine', now_stamp());
		c.commit('doorman');
		core.write_json(STATE, { state: 'ok', at: core.now(), skipped });
		core.bump();
		return { ok: true, skipped };
	}
	let steer = c.get('doorman', 'steer', 'on') == '1' && fs.stat('/etc/config/usteer');
	let r = core.apply(steer ? ['wireless', 'usteer', 'doorman'] : ['wireless', 'doorman'], steer ? ['wifi reload', require('doorman.wifi').USTEER_SVC] : ['wifi reload'], (c) => {
		change(c);
		if (steer) {
			let names = [];
			for (let j in jobs) if (!(j.ssid in names)) push(names, j.ssid);
			c.foreach('usteer', 'usteer', (s) => c.set('usteer', s['.name'], 'ssid_list', names));
		}
	});
	if (r.error) return r;
	core.write_json(STATE, { state: 'checking', at: core.now(), skipped });
	system('/usr/bin/doorman wifi-copy-check >/dev/null 2>&1 </dev/null &');
	return { ok: true, checking: true, skipped };
}

// In the background after adopt(): keep the change when the WiFi is up again.
function check_up() {
	let st = core.read_json(STATE, {});
	system('sleep 3');
	if (!require('doorman.wifi').wait_radios_up(40)) {
		core.revert();
		core.write_json(STATE, { ...st, state: 'failed', at: core.now() });
		return false;
	}
	core.confirm();
	let c = core.cursor();
	c.set('doorman', SEC, 'mine', now_stamp());
	c.commit('doorman');
	core.write_json(STATE, { ...st, state: 'ok', at: core.now() });
	core.bump();
	return true;
}

// For the app. stamp: this router's own WiFi now. copied: where its WiFi came
// from; changed: someone changed it here since.
function status() {
	let c = core.cursor(), own = now_stamp(), at = +(c.get('doorman', SEC, 'at') ?? 0), st = core.read_json(STATE, {});
	return { stamp: own, copied: at ? { stamp: c.get('doorman', SEC, 'stamp') ?? '', from: c.get('doorman', SEC, 'from') ?? '', at,
		changed: st.state != 'checking' && c.get('doorman', SEC, 'mine') != own, state: st.state ?? 'ok', skipped: st.skipped ?? [] }
		: st.state == 'failed' ? { stamp: '', from: '', at: st.at, changed: true, state: 'failed', skipped: [] } : null };
}

return { profile, adopt, check_up, status };
