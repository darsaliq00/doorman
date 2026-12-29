// Doorman backup internet: a second way online that takes over when the main
// connection (wan) has no internet, and hands back when it works again.
//
// The backup is the WiFi uplink (uplink.uc) if there is one, or a second
// cable / USB modem / phone on a port of its own (interface "wanb"). OpenWrt
// already switches when the main connection goes down completely, by route
// metric. The watcher covers the other case, "connected, but nothing
// answers": it pings through the main connection itself, and puts a default
// route to the backup in front while that fails. That route is only in RAM.
// IPv4 only: an IPv6 connection of the main line is left as it is.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const IFACE = 'wanb';
const WIFI = 'wwan';
const MAIN_METRIC = 10;      // given to the main connection before 4.7.0
const FRONT = 5;             // metric of the route that takes over
const HALVES = ['0.0.0.0/1', '128.0.0.0/1'];
const FAILS = 3;             // checks in a row before switching
const GOOD = 6;              // checks in a row before switching back
const STATE = core.RUN + '/failover.json';
const TARGETS = ['1.1.1.1', '8.8.8.8'];

function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : split('' + v, /[ ,]+/); }
function is_ip(x) { return !!match('' + (x ?? ''), /^([0-9]{1,3}\.){3}[0-9]{1,3}$/s); }
function is_dev(x) { return !!match('' + (x ?? ''), /^[A-Za-z0-9_.-]{1,15}$/s); }

function live(name) {
	let out = trim(core.sh('ubus call network.interface.' + name + ' status 2>/dev/null'));
	let j = match(out, /^\{/) ? core.parse_json(out, {}) : {};
	// A default route that isn't used yet is listed under "inactive".
	let gw = null;
	for (let r in [...(j.route ?? []), ...(j.inactive?.route ?? [])])
		if (gw == null && r.target == '0.0.0.0' && r.mask == 0) gw = r.nexthop ?? '';
	return { up: !!j.up, dev: j.l3_device ?? j.device ?? '', address: j['ipv4-address']?.[0]?.address ?? '', gateway: gw };
}

function backup_iface(c) {
	if (c.get('network', IFACE) == 'interface') return IFACE;
	if (c.get('network', WIFI) == 'interface') return WIFI;
	return null;
}

// Is the backup a WiFi network that Doorman joined?
function uses_wifi(c) {
	return c.get('doorman', 'failover', 'on') == '1' && backup_iface(c) == WIFI && c.get('wireless', 'dm_uplink') == 'wifi-iface';
}

function enabled(c) { return c.get('doorman', 'failover', 'on') == '1'; }

function lan_bridge(c) {
	let name = replace(c.get('network', 'lan', 'device') ?? 'br-lan', /\.[0-9]+$/, ''), found = null;
	c.foreach('network', 'device', (s) => { if (s.name == name && s.type == 'bridge') found = s; });
	return found;
}

// Ports that can carry the second connection: the LAN ports, and network
// devices nothing uses yet (a USB modem, or a phone with USB tethering).
function candidates(c) {
	let out = [], used = {}, vlan = false;
	let br = lan_bridge(c);
	c.foreach('network', 'bridge-vlan', (s) => { if (s.device == br?.name) vlan = true; });
	c.foreach('network', 'interface', (s) => { for (let d in as_list(s.device)) used[replace(d, /\.[0-9]+$/, '')] = true; });
	c.foreach('network', 'device', (s) => { for (let d in as_list(s.ports)) used[d] = true; });
	let link = (d) => trim(fs.readfile('/sys/class/net/' + d + '/carrier') ?? '') == '1';
	// With VLANs on the bridge, taking a port out needs the VLAN page first.
	let ports = as_list(br?.ports);
	if (!vlan && length(ports) > 1) for (let p in ports) if (is_dev(p)) push(out, { device: p, kind: 'port', link: link(p) });
	for (let d in fs.lsdir('/sys/class/net') ?? []) {
		if (used[d] || !is_dev(d) || !match(d, /^(usb|eth|wwan|enx|lan|wan)[0-9a-f]*$/s)) continue;
		// Skip the switch's own link to the CPU, and ports that belong to something.
		if (fs.stat('/sys/class/net/' + d + '/dsa') || fs.stat('/sys/class/net/' + d + '/master')) continue;
		push(out, { device: d, kind: match(d, /^(usb|wwan|enx)/) || match(fs.readlink('/sys/class/net/' + d + '/device') ?? '', /[0-9]-[0-9.]+:/) ? 'usb' : 'port', link: link(d) });
	}
	return { list: out, vlan };
}

function status() {
	let c = core.cursor();
	if (c.get('network', 'wan') != 'interface') return { supported: false, note: 'this router has no WAN interface' };
	let b = backup_iface(c), st = core.read_json(STATE, {});
	let bl = b ? live(b) : null, ml = live('wan'), on = enabled(c), cand = candidates(c);
	return {
		supported: true, on,
		active: !on ? null : st.front || (!ml.up && bl?.up) ? 'backup' : 'main',
		since: st.since ?? 0,
		main: { up: ml.up, ok: ml.up && (!on || (st.main_ok ?? true)), address: ml.address },
		backup: b ? { kind: b == WIFI ? 'wifi' : 'cable', up: bl.up, ok: on ? !!st.backup_ok : bl.up, address: bl.address,
			device: b == WIFI ? (c.get('wireless', 'dm_uplink', 'ssid') ?? '') : (c.get('network', IFACE, 'device') ?? ''),
			// The WiFi client is off so that your own WiFi works: "range" or "same" (uplink.uc).
			parked: b == WIFI && c.get('wireless', 'dm_uplink', 'disabled') == '1' ? (c.get('wireless', 'dm_uplink', 'dm_parked') ?? null) : null,
			proto: c.get('network', b, 'proto') } : null,
		candidates: cand.list, vlan: cand.vlan,
	};
}

function wan_zone(c) {
	let z = null;
	c.foreach('firewall', 'zone', (s) => { if (!z && ('wan' in as_list(s.network))) z = s; });
	return z;
}

function drop_front() {
	for (let to in ['default', ...HALVES])
		for (let i = 0; i < 3 && system(sprintf('ip route del %s metric %d 2>/dev/null', to, FRONT)) == 0; i++);
}

function answers(dev) {
	if (!is_dev(dev)) return false;
	for (let t in TARGETS) if (system(sprintf('ping -c 1 -W 2 -I %s %s >/dev/null 2>&1', dev, t)) == 0) return true;
	return false;
}

// Puts the backup in front. The main connection normally has metric 0, which
// no default route can beat, but two halves of the internet do: they are more
// exact. Not past a VPN that takes everything, though: that keeps its place.
function put_front(c, ml, bl) {
	let via = length(bl.gateway ?? '') && bl.gateway != '0.0.0.0' ? 'via ' + bl.gateway + ' ' : '';
	let other = false;
	for (let l in split(trim(core.sh('ip route show default 2>/dev/null')), '\n')) {
		let d = match(l, / dev ([^ ]+)/)?.[1];
		if (d && d != ml.dev && d != bl.dev) other = true;
	}
	for (let to in (other || +(c.get('network', 'wan', 'metric') ?? 0) > FRONT ? ['default'] : HALVES))
		system(sprintf('ip route replace %s %sdev %s metric %d 2>/dev/null', to, via, bl.dev, FRONT));
}

// Setting up a backup must never cost the main connection: if it worked
// before and doesn't afterwards, "doorman wan-heal" dials again, like
// "Reconnect now" in the app. It also covers the automatic undo.
function heal_later() {
	let m = live('wan');
	if (m.up && answers(m.dev))
		system('/usr/bin/doorman wan-heal >/dev/null 2>&1 </dev/null &');
}

function heal() {
	let fails = 0, dialled = 0;
	for (let i = 0; i < 16 && dialled < 2; i++) {
		system('sleep 15');
		let m = live('wan');
		if (m.up && answers(m.dev)) { fails = 0; continue; }
		// Dialling takes a while by itself.
		if (++fails < 4) continue;
		if (core.cursor().get('network', 'wan', 'disabled') == '1') return;
		system('logger -t doorman "the main internet did not come back after a change: dialling again"');
		system('ifup wan >/dev/null 2>&1');
		fails = 0; dialled++;
	}
}

// f: { on, device, proto: dhcp|pppoe|static, username, password, ipaddr,
//      netmask, gateway, wifi }. wifi: the WiFi uplink instead of a cable.
// Without either, the backup that exists is used. Edits [c]; null, or { error }.
function change(c, f) {
	if (c.get('network', 'wan') != 'interface') return { error: 'this router has no WAN interface' };
	let z = wan_zone(c);
	if (!z) return { error: 'no internet (wan) firewall zone' };
	let br = lan_bridge(c);
	// The port of an earlier backup goes back to the LAN.
	let give_back = () => {
		let port = c.get('doorman', 'failover', 'port');
		if (port && br && !(port in as_list(br.ports))) c.set('network', br['.name'], 'ports', [...as_list(br.ports), port]);
		c.delete('doorman', 'failover', 'port');
		c.delete('network', IFACE);
		c.set('firewall', z['.name'], 'network', filter(as_list(z.network), (n) => n != IFACE));
		br = lan_bridge(c); z = wan_zone(c);
	};
	c.set('doorman', 'failover', 'failover');
	if (!f.on) {
		// Off means off: the router doesn't stay on the other WiFi network.
		if (uses_wifi(c)) require('doorman.uplink').leave(c);
		z = wan_zone(c);
		give_back();
		if (c.get('network', 'wan', 'metric') == '' + MAIN_METRIC) c.delete('network', 'wan', 'metric');
		c.delete('doorman', 'failover');
		return null;
	}
	if (f.device) {
		let proto = f.proto ?? 'dhcp';
		if (!(proto in ['dhcp', 'pppoe', 'static'])) return { error: 'pick automatic, PPPoE or fixed address' };
		if (!is_dev(f.device)) return { error: 'bad port' };
		give_back();
		let pick = filter(candidates(c).list, (x) => x.device == f.device)[0];
		if (!pick) return { error: 'that port can\'t be used for a second connection' };
		if (br && f.device in as_list(br.ports)) {
			c.set('network', br['.name'], 'ports', filter(as_list(br.ports), (p) => p != f.device));
			c.set('doorman', 'failover', 'port', f.device);
		}
		c.set('network', IFACE, 'interface');
		c.set('network', IFACE, 'device', f.device);
		c.set('network', IFACE, 'proto', proto);
		c.set('network', IFACE, 'metric', '30');
		if (proto == 'pppoe') {
			if (!length('' + (f.username ?? '')) || !length('' + (f.password ?? ''))) return { error: 'PPPoE needs the user name and password from your ISP' };
			c.set('network', IFACE, 'username', '' + f.username);
			c.set('network', IFACE, 'password', '' + f.password);
			c.set('network', IFACE, 'ipv6', '0');
		} else if (proto == 'static') {
			if (!is_ip(f.ipaddr) || !is_ip(f.gateway) || (f.netmask && !is_ip(f.netmask))) return { error: 'a fixed address needs the address, netmask and gateway' };
			c.set('network', IFACE, 'ipaddr', f.ipaddr);
			c.set('network', IFACE, 'netmask', f.netmask || '255.255.255.0');
			c.set('network', IFACE, 'gateway', f.gateway);
		}
		c.set('firewall', z['.name'], 'network', [...as_list(z.network), IFACE]);
	} else if (f.wifi) {
		if (c.get('network', WIFI) != 'interface') return { error: 'join a WiFi network first' };
		give_back();
	} else if (!backup_iface(c)) return { error: 'pick what the second connection is plugged into, or set up internet over WiFi first' };
	// The main connection is left alone: a new metric there would make it
	// drop and dial again. The backups have higher ones already.
	c.set('doorman', 'failover', 'on', '1');
	return null;
}

function set(f) {
	f ??= {};
	if (require('doorman.mode').behind()) return { error: 'this router is an access point: the main router handles the internet' };
	heal_later();
	if (!f.on && uses_wifi(core.cursor())) return require('doorman.uplink').apply_leave((c) => change(c, f));
	return core.apply(['network', 'firewall', 'doorman'], ['/etc/init.d/network reload', '/etc/init.d/firewall reload'], (c) => change(c, f));
}

// --- The watcher's side ---

let bad = 0, good = 0, n = 0, was_on = false;

function tick() {
	let c = core.cursor();
	if (!enabled(c)) {
		if (was_on) { drop_front(); fs.unlink(STATE); was_on = false; }
		return;
	}
	let st = core.read_json(STATE, null);
	if (!was_on) { was_on = true; bad = good = 0; if (!st) { drop_front(); st = {}; } }
	st ??= {};
	let b = backup_iface(c), ml = live('wan'), bl = b ? live(b) : { up: false };
	let ok = ml.up && answers(ml.dev);
	if (ok) { good++; bad = 0; } else { bad++; good = 0; }
	// The backup is looked at less often, so a metered one stays quiet.
	if (n++ % (st.backup_ok ? 30 : 3) == 0 || st.front || bad >= FAILS) st.backup_ok = bl.up && answers(bl.dev);
	if (ok || bad >= FAILS) st.main_ok = ok;

	let use = st.front ? 'backup' : 'main', before = st.using ?? 'main';
	if (!st.front && bad >= FAILS && ml.up && st.backup_ok) st.front = true;
	else if (st.front && (good >= GOOD || !ml.up || !bl.up)) { st.front = false; drop_front(); }
	// Put in again each time: the backup's gateway may have changed.
	if (st.front) put_front(c, ml, bl);
	use = st.front || (!ml.up && bl.up) ? 'backup' : 'main';
	if (use != before && (use == 'main' ? ml.up : true)) {
		st.using = use; st.since = core.now();
		// Connections made over the other line can't continue: let them start again.
		if (fs.stat('/usr/sbin/conntrack')) system('conntrack -F >/dev/null 2>&1');
		else fs.writefile('/proc/net/nf_conntrack', 'f');
		core.event(use == 'backup' ? 'failover' : 'failback', { via: b == WIFI ? 'wifi' : 'cable' });
	}
	core.write_json(STATE, st);
}

return { status, set, change, uses_wifi, tick, drop_front, heal_later, heal };
