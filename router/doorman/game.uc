// Doorman game mode: the devices you pick go first, big downloads go last.
//
// It works on top of SQM (cake). Turning it on:
//   - switches SQM to cake with four priority lanes (diffserv4) and per-device
//     fairness, remembering the old SQM settings so "off" puts them back;
//   - marks the picked devices' traffic for cake's fast lane (AF41) and
//     connections that have downloaded more than 5 MB for the slow lane (CS1).
// Marks are set on upload. With kmod-sched-ctinfo the same mark is restored on
// the matching download traffic too (doorman_game.qos), so both directions
// get priority. Without it, upload is prioritised and cake's per-device
// fairness still keeps downloads from swamping the game.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const STATE = '/etc/doorman/game.state';     // survives reboots
const LOADED = core.RUN + '/game.loaded';     // addresses in the loaded rules
const PREV = '/etc/doorman/game_sqm_prev.json';
const QOS = '/usr/lib/sqm/doorman_game.qos';
const SQM_KEYS = ['enabled', 'script', 'qdisc', 'qdisc_advanced', 'qdisc_really_really_advanced',
	'squash_dscp', 'squash_ingress', 'iqdisc_opts', 'eqdisc_opts'];

// layer_cake, but on download restore the DSCP mark saved in conntrack.
const QOS_SCRIPT = join('\n', [
	'#!/bin/sh',
	'# Installed by Doorman for game mode. Same as layer_cake.qos, but download',
	'# traffic gets the priority mark that game mode set on its upload (act_ctinfo).',
	'. ${SQM_LIB_DIR}/layer_cake.qos',
	'',
	'ingress() {',
	'    local qdisc',
	'    qdisc=$(select_cake $DEV)',
	'    SILENT=1 $TC qdisc del dev $IFACE handle ffff: ingress',
	'    $TC qdisc add dev $IFACE handle ffff: ingress',
	'    SILENT=1 $TC qdisc del dev $DEV root',
	'    [ "$IGNORE_DSCP_INGRESS" -eq "1" ] && INGRESS_CAKE_OPTS="$INGRESS_CAKE_OPTS besteffort"',
	'    [ "$ZERO_DSCP_INGRESS" -eq "1" ] && INGRESS_CAKE_OPTS="$INGRESS_CAKE_OPTS wash"',
	'    $TC qdisc add dev $DEV root $( get_stab_string ) $qdisc \\',
	'        bandwidth ${DOWNLINK}kbit $( get_cake_lla_string ) ${INGRESS_CAKE_OPTS} ${IQDISC_OPTS}',
	'    $IP link set dev $DEV up',
	'    # DSCP lives in ct mark bits 0xfc000000, valid when bit 0x01000000 is set',
	'    $TC filter add dev $IFACE parent ffff: protocol all prio 10 matchall \\',
	'        action ctinfo dscp 0xfc000000 0x01000000 pipe \\',
	'        action mirred egress redirect dev $DEV',
	'}',
	'']);

function ctinfo_available() {
	return !!(fs.stat('/lib/modules/' + trim(core.sh('uname -r')) + '/act_ctinfo.ko') ||
		match(core.sh('lsmod 2>/dev/null'), /act_ctinfo/));
}

function sqm_section(c) {
	let found = null;
	c.foreach('sqm', 'queue', (s) => { if (!found) found = s['.name']; });
	return found;
}

function sqm_info() {
	if (!fs.stat('/etc/init.d/sqm')) return { installed: false };
	let c = core.cursor();
	let id = sqm_section(c);
	if (!id) return { installed: true, configured: false };
	let down = +(c.get('sqm', id, 'download') ?? 0), up = +(c.get('sqm', id, 'upload') ?? 0);
	return { installed: true, configured: down > 0 && up > 0, id, download: down, upload: up,
		enabled: c.get('sqm', id, 'enabled') == '1' };
}

function gamer_macs() {
	let v = core.cursor().get('doorman', 'game', 'mac');
	return type(v) == 'array' ? v : (v ? split(v, ' ') : []);
}

// IPv4 addresses of the chosen devices, from DHCP leases and the ARP table.
function gamer_ips() {
	let want = {};
	for (let m in gamer_macs()) want[lc(m)] = true;
	let ips = {};
	for (let line in split(fs.readfile('/tmp/dhcp.leases') ?? '', '\n')) {
		let f = split(line, ' ');
		if (length(f) >= 3 && want[lc(f[1])]) ips[f[2]] = true;
	}
	for (let line in split(fs.readfile('/proc/net/arp') ?? '', '\n')) {
		let f = split(replace(trim(line), /\s+/g, ' '), ' ');
		if (length(f) >= 4 && want[lc(f[3])]) ips[f[0]] = true;
	}
	return keys(ips);
}

function is_on() { return trim(fs.readfile(STATE) ?? '') == 'on'; }

// Mark rules. DSCP goes in the packet and, shifted, in the conntrack mark
// (0x89 = AF41, 0x21 = CS1, low bit = valid) for the download side.
function load_rules(on) {
	let wan = require('doorman.system').wan_status().device ?? '';
	let ips = gamer_ips();
	let key = on ? wan + ' ' + join(',', sort(ips)) : 'off';
	if (trim(fs.readfile(LOADED) ?? '') == key && (!on || system('nft list table inet doorman_game >/dev/null 2>&1') == 0)) return;
	core.ensure_dir(core.RUN);
	fs.writefile(LOADED, key);
	system('nft delete table inet doorman_game 2>/dev/null');
	if (!on) {
		system('conntrack -U --mark 0/0xff000000 >/dev/null 2>&1');
		return;
	}
	let f = core.RUN + '/game.nft';
	fs.writefile(f, sprintf(`table inet doorman_game {
	set gamers { type ipv4_addr; %s }
	chain post {
		type filter hook postrouting priority 10; policy accept;
		oifname != "%s" return
		ip saddr @gamers ip dscp set af41 ct mark set ct mark & 0x00ffffff | 0x89000000 return
		ct reply bytes > 5000000 ip dscp set cs1 ct mark set ct mark & 0x00ffffff | 0x21000000 return
		ct mark set ct mark & 0x00ffffff
	}
}
`, length(ips) ? 'elements = { ' + join(', ', ips) + ' }' : '', wan));
	system('nft -f ' + f + ' 2>/dev/null');
}

// SQM settings game mode needs. The old ones are saved for "off".
function sqm_game(on) {
	let s = sqm_info();
	if (!s.id) return;
	let c = core.cursor();
	if (on) {
		let prev = {};
		for (let k in SQM_KEYS) prev[k] = c.get('sqm', s.id, k);
		core.ensure_dir('/etc/doorman');
		if (!fs.stat(PREV)) core.write_json(PREV, prev);
		let ct = ctinfo_available();
		if (ct && !fs.stat(QOS)) fs.writefile(QOS, QOS_SCRIPT);
		c.set('sqm', s.id, 'enabled', '1');
		c.set('sqm', s.id, 'qdisc', 'cake');
		c.set('sqm', s.id, 'script', ct ? 'doorman_game.qos' : 'layer_cake.qos');
		c.set('sqm', s.id, 'qdisc_advanced', '1');
		c.set('sqm', s.id, 'qdisc_really_really_advanced', '1');
		c.set('sqm', s.id, 'squash_dscp', '0');
		c.set('sqm', s.id, 'squash_ingress', '0');
		c.set('sqm', s.id, 'iqdisc_opts', 'diffserv4 dual-dsthost nat ingress');
		c.set('sqm', s.id, 'eqdisc_opts', 'diffserv4 dual-srchost nat');
	} else {
		let prev = core.read_json(PREV, null);
		if (!prev) return;
		for (let k in SQM_KEYS) {
			if (prev[k] == null) c.delete('sqm', s.id, k);
			else c.set('sqm', s.id, k, prev[k]);
		}
		fs.unlink(PREV);
	}
	c.commit('sqm');
	system('/etc/init.d/sqm enable >/dev/null 2>&1; /etc/init.d/sqm restart >/dev/null 2>&1');
}

// Called once a minute: gamers may have got new addresses.
function refresh() {
	if (is_on()) load_rules(true);
}

// Devices picked earlier by IP (an older gamemode script) become picked by MAC.
function migrate() {
	if (length(gamer_macs()) || core.cursor().get('doorman', 'game', 'migrated')) return;
	let m = match(fs.readfile('/usr/bin/gamemode') ?? '', /GAMERS="([^"]*)"/);
	let c = core.cursor();
	c.set('doorman', 'game', 'game');
	c.set('doorman', 'game', 'migrated', '1');
	if (m) {
		let want = {};
		for (let ip in split(trim(m[1]), /[, ]+/)) if (length(ip)) want[ip] = true;
		let macs = {};
		for (let line in split(fs.readfile('/tmp/dhcp.leases') ?? '', '\n')) {
			let f = split(line, ' ');
			if (length(f) >= 3 && want[f[2]]) macs[lc(f[1])] = true;
		}
		for (let line in split(fs.readfile('/proc/net/arp') ?? '', '\n')) {
			let f = split(replace(trim(line), /\s+/g, ' '), ' ');
			if (length(f) >= 4 && want[f[0]] && f[3] != '00:00:00:00:00:00') macs[lc(f[3])] = true;
		}
		if (length(keys(macs))) c.set('doorman', 'game', 'mac', keys(macs));
	}
	c.commit('doorman');
}

function status() {
	migrate();
	let s = sqm_info();
	return {
		on: is_on(), off_at: is_on() ? off_at() : 0, gamers: gamer_macs(), gamers_ips: gamer_ips(),
		sqm: s, needs_sqm: !s.installed ? 'install' : (!s.configured ? 'setup' : null),
		download_priority: ctinfo_available(),
	};
}

// When it turns itself off, or 0.
function off_at(at) {
	let c = core.cursor(), was = +(c.get('doorman', 'game', 'off_at') ?? 0);
	if (at == null || at == was) return was;
	c.set('doorman', 'game', 'game');
	if (at) c.set('doorman', 'game', 'off_at', '' + at); else c.delete('doorman', 'game', 'off_at');
	c.commit('doorman');
	return at;
}

// hours: on for so long only (tick).
function set(on, hours) {
	let s = sqm_info();
	if (on && !s.installed) return { error: 'game mode needs SQM: install sqm-scripts first', needs_sqm: 'install' };
	if (on && !s.configured) return { error: 'game mode needs SQM set up with your line speed first', needs_sqm: 'setup' };
	off_at(on && hours > 0 ? core.now() + hours * 3600 : 0);
	if (!!on == is_on()) return status();
	core.ensure_dir('/etc/doorman');
	fs.writefile(STATE, on ? 'on' : 'off');
	sqm_game(on);
	load_rules(on);
	core.event('gamemode', { on: !!on });
	return status();
}

function set_gamers(macs) {
	let c = core.cursor();
	c.set('doorman', 'game', 'game');
	c.set('doorman', 'game', 'migrated', '1');
	c.delete('doorman', 'game', 'mac');
	let ok = filter(map(macs ?? [], (m) => lc('' + m)), (m) => match(m, /^([0-9a-f]{2}:){5}[0-9a-f]{2}$/s));
	if (length(ok)) c.set('doorman', 'game', 'mac', ok);
	c.commit('doorman');
	if (is_on()) load_rules(true);
	return status();
}

// Live ping and jitter to the internet, for the game mode card.
function ping() {
	let t = [];
	for (let target in core.PING_TARGETS) {
		let out = core.sh('ping -c 5 -W 1 ' + target + ' 2>/dev/null');
		t = map(match(out, /time=([0-9.]+)/g) ?? [], (m) => +m[1]);
		if (length(t)) break;
	}
	if (!length(t)) return { ok: false };
	let sum = 0, jit = 0;
	for (let i = 0; i < length(t); i++) {
		sum += t[i];
		if (i) { let d = t[i] - t[i - 1]; jit += d < 0 ? -d : d; }
	}
	return { ok: true, ping_ms: sum / length(t), jitter_ms: length(t) > 1 ? jit / (length(t) - 1) : 0,
		lost: 5 - length(t) };
}

// Called by the watcher.
function tick() { let at = off_at(); if (at && core.now() >= at) set(false); }

return { status, set, set_gamers, ping, refresh, tick };
