// Doorman WiFi passwords: one per person on the home WiFi, and guest passes.
//
// Everyone joins the same WiFi name, each with a password of their own. So one
// person's can be taken away without a new password for all the others. A guest
// pass is the same on the guest WiFi, and stops working after some hours: its
// QR code joins the WiFi by itself, with nothing to type.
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
		if (!net || s.net == net) push(out, { id: s['.name'], net: s.net ?? 'home', name: s.name ?? '', key: s.key ?? '', until: +(s.until ?? 0), made: +(s.made ?? 0) });
	});
	return out;
}

function over(k) { return k.until > 0 && core.now() >= k.until; }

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
		let txt = file_text(keys_of(c, net));
		for (let i in ifaces(c, net)) {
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
		if (!on) for (let k in keys_of(c, net)) c.delete('doorman', k.id);
		c.set('doorman', 'wifikeys', 'wifikeys');
		c.set('doorman', 'wifikeys', net, on ? '1' : '0');
		fit(c);
		write_files(c);
	});
	return r;
}

function rand_id() { return 'k_' + trim(core.sh("head -c 4 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'")); }

// f: { net, name, hours, key }. Hours only for guests; key is made up when empty.
function add(f) {
	let c = core.cursor(), net = f?.net, e = check(c, net);
	if (e) return { error: e };
	let name = clean(f.name, 30), hours = int(f.hours ?? 0), all = keys_of(c), list = ifaces(c, net);
	if (net == 'home' && !length(name)) return { error: 'give a name' };
	if (net == 'guest' && !(hours >= 1 && hours <= MAX_HOURS)) return { error: 'hours must be 1-' + MAX_HOURS };
	if (length(filter(all, (k) => k.net == net)) >= MAX) return { error: 'that\'s enough passwords (' + MAX + ')' };
	if (net == 'guest' && !length(filter(list, (i) => i.enabled))) return { error: 'turn guest WiFi on first' };
	let key = '' + (f.key ?? '');
	if (!length(key)) key = require('doorman.wifi').new_key();
	if (!key) return { error: 'could not make a password' };
	if (length(key) < 8 || length(key) > 63 || !match(key, /^[ -~]+$/s) || key != trim(key)) return { error: 'password must be 8-63 letters, digits and signs' };
	for (let k in all) if (k.key == key) return { error: 'someone has this password already' };
	for (let i in list) if (i.key == key) return { error: 'that is the WiFi\'s own password: pick another one' };
	let id = rand_id();
	let put = (c) => {
		c.set('doorman', id, 'wifikey');
		c.set('doorman', id, 'net', net);
		c.set('doorman', id, 'name', name);
		c.set('doorman', id, 'key', key);
		c.set('doorman', id, 'made', '' + core.now());
		if (net == 'guest') c.set('doorman', id, 'until', '' + (core.now() + hours * 3600));
	};
	let out = { id, net, name, key, ssid: filter(list, (i) => i.fits)[0].ssid, until: net == 'guest' ? core.now() + hours * 3600 : 0 };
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

// Which network a password is for (for the permission it needs).
function net_of(id) { return filter(keys_of(core.cursor()), (x) => x.id == id)[0]?.net; }

// show: { home, guest }, whether this person may see those passwords.
function status(show) {
	let c = core.cursor(), out = {}, who = null, names = {};
	for (let net in NETS) {
		let on = is_on(c, net), all = ifaces(c, net), good = filter(all, (i) => i.fits), list = [];
		if (on && !who) {
			who = joined();
			for (let d in require('doorman.devices').all()) names[d.mac] = d.name || d.hostname || d.mac;
		}
		for (let k in keys_of(c, net)) {
			if (over(k)) continue;
			let macs = filter(keys(who ?? {}), (m) => who[m] == k.id);
			push(list, { id: k.id, name: k.name, until: k.until, made: k.made, key: show?.[net] ? k.key : null,
				devices: map(macs, (m) => ({ mac: m, name: names[m] ?? m })) });
		}
		out[net] = { on, why: check(c, net) ?? '', ssid: good[0]?.ssid ?? all[0]?.ssid ?? '', enabled: length(filter(good, (i) => i.enabled)) > 0,
			wpa3: length(filter(good, (i) => !!match(i.encryption, /^sae/))) > 0, list };
	}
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
		let portal = require('doorman.portal');
		if (portal.conf(c).on) {
			let who = joined(), until = {}, in_now = portal.allowed();
			for (let k in keys_of(c, 'guest')) until[k.id] = k.until;
			for (let mac, id in who) {
				let left = (until[id] ?? 0) - core.now();
				if (left > 0 && in_now[mac] == null) portal.let_in(mac, int((left + 3599) / 3600));
			}
		}
	}
}

return { take_over, kick, status, set, add, del, net_of, tick, fit, ifaces, keys_of, file_text, parse_log, write_files, is_on };
