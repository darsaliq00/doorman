// Doorman WiFi passwords: one per person on the home WiFi, and guest passes.
//
// Everyone joins the same WiFi name, each with a password of their own. So one
// person's can be taken away without a new password for all the others. A guest
// pass is the same on the guest WiFi, and stops working after some hours: its
// QR code joins the WiFi by itself, with nothing to type. The app calls it a
// visitor card: its hours can also start when the visitor joins for the first
// time, and the owner sees when they came and left (visits.json).
//
// hostapd reads such passwords from a file (wpa_psk_file) and takes a changed
// file over while the WiFi keeps running. That works for WPA2 only: with WPA3
// a device proves its password in a way that needs a single one. So the
// network is switched to WPA2 while this is on, and back when it's turned off.
//
// The passwords are "wifikey" sections in /etc/config/doorman; the files are
// in RAM and written again when the router starts (tick).
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = '/var/run';
const PREFIX = DIR + '/doorman-psk-';          // + the network's section name
const WHO = core.RUN + '/wifikeys.json';       // mac -> id of the password it joined with ('' = the usual one)
const VISITS = '/etc/doorman/visits.json';     // id of a pass -> { name, made, came, seen, ended, devices }
const KEEP_VISITS = 30 * 86400;                // after it ended
const UNUSED = 30 * 86400;                     // a card nobody used by then ends
const LOOK_EVERY = 20;
const BACK_AFTER = 1800;                       // gone this long and here again: tell once more
const NETS = ['home', 'guest'];
const MAX = 40;
const MAX_HOURS = 24 * 30;
const RELOAD = ['wifi reload'];

function clean(x, n) { return substr(trim(replace('' + (x ?? ''), /[[:cntrl:]]+/g, ' ')), 0, n); }

function is_on(c, net) { return c.get('doorman', 'wifikeys', net) == '1'; }

// The access points of this router that belong to the home or guest network.
function ifaces(c, net) {
	let out = [], bands = {};
	c.foreach('wireless', 'wifi-device', (r) => { bands[r['.name']] = r.band ?? (r.hwmode == '11a' ? '5g' : '2g'); });
	c.foreach('wireless', 'wifi-iface', (s) => {
		if ((s.mode ?? 'ap') != 'ap') return;
		let nets = type(s.network) == 'array' ? s.network : split(s.network ?? '', ' ');
		if (!((net == 'guest' ? 'guest' : 'lan') in nets)) return;
		let enc = s.encryption ?? 'none';
		push(out, { id: s['.name'], ssid: s.ssid ?? '', key: s.key ?? '', encryption: enc, enabled: s.disabled != '1', band: bands[s.device] ?? '',
			// 6 GHz is WPA3 only; an open network or a login server has no such passwords.
			fits: bands[s.device] != '6g' && !!match(enc, /^(psk|sae)/) });
	});
	return out;
}

// Every password: { id, net, name, key, until, made }.
function keys_of(c, net) {
	let out = [];
	c.foreach('doorman', 'wifikey', (s) => {
		if (!net || s.net == net) push(out, { id: s['.name'], net: s.net ?? 'home', name: s.name ?? '', key: s.key ?? '', until: +(s.until ?? 0), made: +(s.made ?? 0), hours: +(s.hours ?? 0), band: s.band ?? '' });
	});
	return out;
}

// hours: the clock hasn't started yet, it does when the visitor joins.
function over(k) { return k.until > 0 ? core.now() >= k.until : k.hours > 0 && core.now() - k.made > UNUSED; }

// hostapd's file: which password, for which device (all zeros: any).
function file_text(list) {
	return join('', map(filter(list, (k) => !over(k) && length(k.key)), (k) => sprintf('keyid=%s 00:00:00:00:00:00 %s\n', k.id, k.key)));
}

// Make the networks fit the setting: WPA2 and the file while it's on, what
// they had before when it's off. Other parts that change the networks call it
// too (wifi.uc). True when something was changed.
function fit(c) {
	let prev = core.parse_json(c.get('doorman', 'wifikeys', 'prev') ?? '', {}), changed = false;
	for (let net in NETS) for (let i in ifaces(c, net)) {
		let file = PREFIX + i.id, now = c.get('wireless', i.id, 'wpa_psk_file');
		if (is_on(c, net)) {
			if (!i.fits) continue;
			if (now != file) { c.set('wireless', i.id, 'wpa_psk_file', file); changed = true; }
			if (match(i.encryption, /^sae/)) { prev[i.id] = i.encryption; c.set('wireless', i.id, 'encryption', 'psk2'); changed = true; }
		} else if (now == file) {
			c.delete('wireless', i.id, 'wpa_psk_file');
			if (prev[i.id] && i.encryption == 'psk2') c.set('wireless', i.id, 'encryption', prev[i.id]);
			delete prev[i.id];
			changed = true;
		}
	}
	if (changed && c.get('doorman', 'wifikeys')) {
		if (length(prev)) c.set('doorman', 'wifikeys', 'prev', sprintf('%J', prev)); else c.delete('doorman', 'wifikeys', 'prev');
	}
	return changed;
}

// Write the files. hostapd runs as its own user and must be able to read them.
function write_files(c) {
	let changed = false;
	for (let net in NETS) {
		if (!is_on(c, net)) continue;
		let list = keys_of(c, net);
		for (let i in ifaces(c, net)) {
			// A password can be for one band only.
			let txt = file_text(filter(list, (k) => !length(k.band) || k.band == i.band));
			let f = PREFIX + i.id;
			if (!i.fits || fs.readfile(f) === txt) continue;
			let tmp = f + '.tmp';
			fs.writefile(tmp, '');
			if (!fs.chown(tmp, 'root', 'network')) fs.chmod(tmp, 0644); else fs.chmod(tmp, 0640);
			fs.writefile(tmp, txt);
			fs.rename(tmp, f);
			changed = true;
		}
	}
	return changed;
}

// hostapd reads its files again; whoever is connected stays connected.
function take_over() { return system("ubus call hostapd reload '{}' >/dev/null 2>&1") == 0; }

function live(c, net) {
	let names = require('doorman.wifi').ifnames();
	return filter(map(filter(ifaces(c, net), (i) => i.fits), (i) => names[i.id]), (x) => x && match(x, /^[A-Za-z0-9_.-]{1,15}$/s));
}

// --- Who joined with which password ---

// hostapd writes it to the system log: "AP-STA-CONNECTED <mac> ... keyid=<id>".
function parse_log(txt, who) {
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /AP-STA-CONNECTED ([0-9a-f:]{17})( .*)?$/);
		if (m) who[m[1]] = match(m[2] ?? '', / keyid=(k_[0-9a-f]+)/)?.[1] ?? '';
	}
	return who;
}

function joined() {
	let old = core.read_json(WHO, {}), who = parse_log(core.sh('logread -e AP-STA-CONNECTED 2>/dev/null'), { ...old });
	if (sprintf('%J', who) != sprintf('%J', old)) { core.ensure_dir(core.RUN); core.write_json(WHO, who); }
	return who;
}

// Whoever used one of these passwords has to leave: hostapd checks a password
// only when a device joins. Devices nobody knows the password of leave too;
// with a good one they are back within seconds.
function kick(c, net, ids) {
	let who = joined(), gone = {}, n = 0;
	for (let id in ids) gone[id] = true;
	for (let ifn in live(c, net)) {
		let r = core.parse_json(core.sh(sprintf('ubus call hostapd.%s get_clients', ifn)), {});
		for (let mac in keys(r?.clients ?? {})) {
			if (!match(mac, /^[0-9a-f:]{17}$/s) || (who[mac] != null && !gone[who[mac]])) continue;
			system(sprintf("ubus call hostapd.%s del_client '{\"addr\":\"%s\",\"reason\":5,\"deauth\":true,\"ban_time\":0}' >/dev/null 2>&1", ifn, mac));
			n++;
		}
	}
	for (let mac, id in who) if (gone[id]) {
		// A guest pass opened the login page as well.
		if (net == 'guest') require('doorman.portal').kick(mac);
		delete who[mac];
	}
	core.write_json(WHO, who);
	return n;
}

// --- Visitors: when they came and left ---

function visits() { return core.read_json(VISITS, {}); }

function save_visits(v) {
	for (let id, x in v) if (x.ended && core.now() - x.ended > KEEP_VISITS) delete v[id];
	core.ensure_dir('/etc/doorman');
	core.write_json(VISITS, v);
	fs.chmod(VISITS, 0600);
}

// Passes that stop: the visit is over too.
function end_visits(list) {
	let v = visits(), n = 0;
	for (let k in list) if (v[k.id] && !v[k.id].ended) { v[k.id].ended = core.now(); n++; }
	if (n) save_visits(v);
}

// Which passes have a device on the WiFi right now: { id: [mac, ...] }
function here(c, who) {
	let out = {};
	for (let ifn in live(c, 'guest')) {
		let r = core.parse_json(core.sh(sprintf('ubus call hostapd.%s get_clients', ifn)), {});
		for (let mac in keys(r?.clients ?? {})) if (length(who[mac] ?? '')) push(out[who[mac]] ??= [], mac);
	}
	return out;
}

// seen_at: when each visitor was last on the WiFi. In RAM, and written down
// when they came, went, or the pass ended: not every few seconds.
let seen_at = {}, looked = 0;
function look(c) {
	let now = core.now();
	if (now - looked < LOOK_EVERY && now >= looked) return;
	looked = now;
	let list = keys_of(c, 'guest');
	if (!length(list)) return;
	let who = joined(), on = here(c, who), v = visits(), changed = false, started = false, names = null;
	for (let k in list) {
		let x = v[k.id], macs = on[k.id];
		if (macs) {
			// After a restart: still here is not the same as here again.
			let last = seen_at[k.id] ?? (x?.here ? now : x?.seen) ?? 0;
			seen_at[k.id] = now;
			if (!x) x = v[k.id] = { name: k.name, made: k.made, came: now, seen: now, here: true, devices: [] };
			if (!names) { names = {}; for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname; }
			for (let m in macs) {
				let n = names[m] || 'A device';
				if (length(x.devices) < 6 && !(n in x.devices)) { push(x.devices, n); changed = true; }
			}
			// The hours of a card that waited start now.
			if (!k.until && k.hours) {
				k.until = now + k.hours * 3600;
				c.set('doorman', k.id, 'until', '' + k.until);
				c.delete('doorman', k.id, 'hours');
				started = true;
			}
			if (!x.here || last == 0) { x.here = true; x.seen = now; changed = true; }
			if (last == 0 || now - last > BACK_AFTER) {
				changed = true;
				core.event('visitor', { id: k.id, name: k.name, back: last > 0, until: k.until });
			}
		} else if (x?.here && now - (seen_at[k.id] ?? x.seen) >= 300) {
			// Phones drop off while they sleep: gone after 5 minutes.
			x.here = false; x.seen = seen_at[k.id] ?? x.seen; changed = true;
		}
	}
	if (started) c.commit('doorman');
	if (changed) { save_visits(v); core.bump(); }
}

// Cards that ended, newest first; and forgetting them.
function past() {
	let v = visits();
	return sort(map(filter(keys(v), (id) => v[id].ended), (id) => ({ id, name: v[id].name, came: v[id].came, left: min(v[id].seen, v[id].ended), devices: v[id].devices ?? [] })),
		(a, b) => b.came - a.came);
}
function forget_past() {
	let v = visits();
	for (let id in keys(v)) if (v[id].ended) delete v[id];
	save_visits(v);
	return { ok: true };
}

// --- Asked by the app ---

function check(c, net) {
	if (!(net in NETS)) return 'unknown network';
	let all = ifaces(c, net);
	if (!length(all)) return net == 'guest' ? 'set up guest WiFi first' : 'this router has no home WiFi';
	if (!length(filter(all, (i) => i.fits))) return 'this WiFi has no password, or uses a login server, so it can\'t have more passwords';
	return null;
}

// Turn it on or off for the home or guest WiFi. Off removes the passwords.
function set(net, on) {
	let e = check(core.cursor(), net);
	if (e) return { error: e };
	let r = core.apply(['wireless', 'doorman'], RELOAD, (c) => {
		if (!on) { end_visits(keys_of(c, net)); for (let k in keys_of(c, net)) c.delete('doorman', k.id); }
		c.set('doorman', 'wifikeys', 'wifikeys');
		c.set('doorman', 'wifikeys', net, on ? '1' : '0');
		fit(c);
		write_files(c);
	});
	return r;
}

function rand_id() { return 'k_' + trim(core.sh("head -c 4 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'")); }

// The networks a password works on.
function for_band(list, band) { return filter(list, (i) => i.fits && (!length(band) || i.band == band)); }

// f: { net, name, hours, key, from_first, band }. band: '2g' or '5g' for that
// one only, at home. Hours only for guests, from now or
// from when they first join; key is made up when empty.
function add(f) {
	let c = core.cursor(), net = f?.net, e = check(c, net);
	if (e) return { error: e };
	let name = clean(f.name, 30), hours = int(f.hours ?? 0), all = keys_of(c), list = ifaces(c, net);
	if (net == 'home' && !length(name)) return { error: 'give a name' };
	if (net == 'guest' && !(hours >= 1 && hours <= MAX_HOURS)) return { error: 'hours must be 1-' + MAX_HOURS };
	if (length(filter(all, (k) => k.net == net)) >= MAX) return { error: 'that\'s enough passwords (' + MAX + ')' };
	let band = net == 'home' ? '' + (f.band ?? '') : '';
	if (length(band) && !length(for_band(list, band))) return { error: 'there is no such WiFi for this password' };
	if (net == 'guest' && !length(filter(list, (i) => i.enabled))) return { error: 'turn guest WiFi on first' };
	let key = '' + (f.key ?? '');
	if (!length(key)) key = require('doorman.wifi').new_key();
	if (!key) return { error: 'could not make a password' };
	if (length(key) < 8 || length(key) > 63 || !match(key, /^[ -~]+$/s) || key != trim(key)) return { error: 'password must be 8-63 letters, digits and signs' };
	for (let k in all) if (k.key == key) return { error: 'someone has this password already' };
	for (let i in list) if (i.key == key) return { error: 'that is the WiFi\'s own password: pick another one' };
	let id = rand_id(), later = net == 'guest' && !!f.from_first, until = net == 'guest' && !later ? core.now() + hours * 3600 : 0;
	let put = (c) => {
		c.set('doorman', id, 'wifikey');
		c.set('doorman', id, 'net', net);
		c.set('doorman', id, 'name', name);
		c.set('doorman', id, 'key', key);
		c.set('doorman', id, 'made', '' + core.now());
		if (length(band)) c.set('doorman', id, 'band', band);
		if (later) c.set('doorman', id, 'hours', '' + hours);
		else if (until) c.set('doorman', id, 'until', '' + until);
	};
	let out = { id, net, name, key, band, ssid: for_band(list, band)[0].ssid, until, hours: later ? hours : 0 };
	// The first one switches the network to WPA2: WiFi starts again.
	if (!is_on(c, net)) {
		let r = core.apply(['wireless', 'doorman'], RELOAD, (c) => {
			c.set('doorman', 'wifikeys', 'wifikeys');
			c.set('doorman', 'wifikeys', net, '1');
			put(c);
			fit(c);
			write_files(c);
		});
		return r.error ? r : { ...r, ...out };
	}
	put(c);
	c.commit('doorman');
	write_files(c);
	if (!take_over()) return { error: 'the WiFi didn\'t take the new password over: restart the WiFi' };
	core.bump();
	return { ok: true, ...out };
}

function drop(c, list) {
	end_visits(list);
	let nets = {};
	for (let k in list) { c.delete('doorman', k.id); nets[k.net] ??= []; push(nets[k.net], k.id); }
	c.commit('doorman');
	write_files(c);
	let ok = take_over();
	for (let net, ids in nets) kick(c, net, ids);
	core.bump();
	return ok;
}

function del(id) {
	let c = core.cursor(), k = filter(keys_of(c), (x) => x.id == id)[0];
	if (!k) return { error: 'no such password' };
	if (!drop(c, [k])) return { error: 'the password is removed, but the WiFi didn\'t notice: restart the WiFi' };
	return { ok: true, name: k.name, net: k.net };
}

// Another band for someone's password at home; '' is every band.
function set_band(id, band) {
	let c = core.cursor(), k = filter(keys_of(c, 'home'), (x) => x.id == id)[0];
	if (!k) return { error: 'no such password' };
	band = '' + (band ?? '');
	if (length(band) && !length(for_band(ifaces(c, 'home'), band))) return { error: 'there is no such WiFi for this password' };
	if (band == k.band) return { ok: true };
	if (length(band)) c.set('doorman', id, 'band', band); else c.delete('doorman', id, 'band');
	c.commit('doorman');
	write_files(c);
	if (!take_over()) return { error: 'the WiFi didn\'t take the change over: restart the WiFi' };
	// Who is on the band it no longer works on has to leave.
	if (length(band)) kick(c, 'home', [id]);
	core.bump();
	return { ok: true, name: k.name };
}

// Which network a password is for (for the permission it needs).
function net_of(id) { return filter(keys_of(core.cursor()), (x) => x.id == id)[0]?.net; }

// show: { home, guest }, whether this person may see those passwords.
// visitors: whether they may see who came and when.
function status(show, visitors) {
	let c = core.cursor(), out = {}, who = null, names = {}, v = visitors ? visits() : {};
	for (let net in NETS) {
		let on = is_on(c, net), all = ifaces(c, net), good = filter(all, (i) => i.fits), list = [];
		if (on && !who) {
			who = joined();
			for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname || d.mac;
		}
		for (let k in keys_of(c, net)) {
			if (over(k)) continue;
			let macs = filter(keys(who ?? {}), (m) => who[m] == k.id);
			push(list, { id: k.id, name: k.name, until: k.until, made: k.made, hours: k.until ? 0 : k.hours,
				band: k.band, ssid: for_band(all, k.band)[0]?.ssid ?? '',
				came: v[k.id]?.came ?? 0, here: !!v[k.id]?.here, seen: v[k.id]?.here ? core.now() : (v[k.id]?.seen ?? 0), key: show?.[net] ? k.key : null,
				devices: map(macs, (m) => ({ mac: m, name: names[m] ?? m })) });
		}
		out[net] = { on, why: check(c, net) ?? '', ssid: good[0]?.ssid ?? all[0]?.ssid ?? '', enabled: length(filter(good, (i) => i.enabled)) > 0,
			wpa3: length(filter(good, (i) => !!match(i.encryption, /^sae/))) > 0, list,
			bands: map(good, (i) => ({ band: i.band, ssid: i.ssid, enabled: i.enabled })) };
	}
	out.guest.from_first = true;               // this router can start the hours later
	if (visitors) out.guest.past = past();
	return out;
}

// Called by the watcher every loop: files after a start, passes that ran out,
// guests with a pass past the login page.
function tick() {
	let c = core.cursor();
	if (!is_on(c, 'home') && !is_on(c, 'guest')) return;
	let old = filter(keys_of(c), over);
	if (length(old)) drop(c, old);
	else if (write_files(c)) take_over();
	if (is_on(c, 'guest')) {
		look(c);
		let portal = require('doorman.portal');
		if (portal.conf(c).on) {
			let who = joined(), until = {}, in_now = portal.allowed();
			for (let k in keys_of(c, 'guest')) until[k.id] = k.until || (k.hours ? core.now() + 3600 : 0);
			for (let mac, id in who) {
				let left = (until[id] ?? 0) - core.now();
				if (left > 0 && in_now[mac] == null) portal.let_in(mac, int((left + 3599) / 3600));
			}
		}
	}
}

return { take_over, kick, status, set, add, del, set_band, forget_past, net_of, tick, look, fit, ifaces, keys_of, file_text, parse_log, write_files, is_on };
