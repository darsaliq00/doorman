// Doorman system: router info, reboot, lights, LuCI login, firmware, backup.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

function ubus_json(path, method, args) {
	let out = trim(core.sh(sprintf('ubus call %s %s %s', path, method, core.shq(sprintf('%J', args ?? {})))));
	return match(out, /^[[{]/) ? core.parse_json(out, null) : null;
}

function wan_status() {
	// Whichever interface holds the default route is "the internet".
	let dump = ubus_json('network.interface', 'dump') ?? {};
	for (let i in dump.interface ?? []) {
		for (let r in i.route ?? [])
			if (r.target == '0.0.0.0' && r.mask == 0 && i.up)
				return {
					interface: i.interface, proto: i.proto, up: true, uptime: i.uptime,
					ip: i['ipv4-address']?.[0]?.address ?? '', gateway: r.nexthop ?? '',
					device: i.l3_device ?? i.device ?? '', dns: i['dns-server'] ?? [],
				};
	}
	return { up: false };
}

function temperature() {
	let best = null;
	for (let p in fs.glob('/sys/class/thermal/thermal_zone*/temp')) {
		let t = +(trim(fs.readfile(p) ?? '0')) / 1000;
		if (t > 0 && (best == null || t > best)) best = t;
	}
	return best;
}

function info() {
	let b = ubus_json('system', 'board') ?? {}, s = ubus_json('system', 'info') ?? {};
	let mem = s.memory ?? {};
	return {
		model: b.model ?? '', hostname: b.hostname ?? '',
		firmware: b.release?.description ?? '', version: b.release?.version ?? '',
		target: b.release?.target ?? '', kernel: b.kernel ?? '',
		uptime: s.uptime ?? 0, load: map(s.load ?? [], (x) => x / 65536.0),
		memory: { total: mem.total, available: mem.available ?? mem.free },
		temperature: temperature(),
		wan: wan_status(),
		lan_ip: core.cursor().get('network', 'lan', 'ipaddr') ?? '',
		tailscale_ip: trim(core.sh('tailscale ip -4 2>/dev/null | head -1')),
		pending_change: core.pending_change(),
		lights_on: core.cursor().get('doorman', 'main', 'lights_off') != '1',
		time: core.now(),
	};
}

function reboot() {
	require('doorman.alerts').mark_planned('app');
	core.event('reboot', { by: 'app' });
	system('(sleep 3; reboot) >/dev/null 2>&1 </dev/null &');
	return { ok: true };
}

// --- Lights ---

function leds() {
	let out = [];
	for (let p in fs.glob('/sys/class/leds/*')) {
		let name = fs.basename(p);
		let trig = fs.readfile(p + '/trigger') ?? '';
		let cur = match(trig, /\[([^\]]+)\]/);
		push(out, {
			name, brightness: +(trim(fs.readfile(p + '/brightness') ?? '0')),
			max: +(trim(fs.readfile(p + '/max_brightness') ?? '1')),
			trigger: cur ? cur[1] : 'none',
			// Port lights are named after a switch port or PHY.
			port: !match(name, /mt76|wlan|radio|wifi|status|power|usb/) && !!match(name, /lan|wan|eth|port|mdio|mt753|:0[0-9]:/),
		});
	}
	return {
		leds: out,
		status_service: !!fs.stat('/etc/init.d/ledstatus'),
		rgb: require('doorman.rgb').status(),
	};
}

function led_set(name, f) {
	let p = '/sys/class/leds/' + replace('' + name, /[^A-Za-z0-9:_.-]/g, '');
	if (!fs.stat(p)) return { error: 'no such light' };
	if (f.trigger) fs.writefile(p + '/trigger', '' + f.trigger);
	if ('brightness' in f) {
		fs.writefile(p + '/trigger', 'none');
		fs.writefile(p + '/brightness', '' + int(f.brightness));
	}
	return { ok: true };
}


function port_lights(on) {
	let sysfs = filter(leds().leds, (l) => l.port);
	for (let l in sysfs) {
		let p = '/sys/class/leds/' + l.name;
		if (on) system(`echo netdev > ${p}/trigger 2>/dev/null`);
		else { fs.writefile(p + '/trigger', 'none'); fs.writefile(p + '/brightness', '0'); }
	}
	// Switch chips without LED drivers (e.g. MT7531 on many boards) light the
	// ports in hardware; their PHY LED registers don't change them (tested on
	// a JioRouter AX6000), so there is nothing to switch.
	return { ok: true, method: length(sysfs) ? 'sysfs' : 'unsupported' };
}

// All lights off/on. Restores the router's own light setup when turning on.
// Each light's state before "all lights off", so "on" can put back exactly
// what the router had (also lights it sets up itself at boot, which
// /etc/init.d/led doesn't know about).
const LED_SAVED = '/etc/doorman/leds_saved.json';
const LED_EXTRA = ['device_name', 'link', 'tx', 'rx', 'interval', 'delay_on', 'delay_off', 'invert'];

function led_snapshot() {
	let out = {};
	for (let p in fs.glob('/sys/class/leds/*')) {
		let m = match(fs.readfile(p + '/trigger') ?? '', /\[([^\]]+)\]/);
		let s = { trigger: m ? m[1] : 'none', brightness: trim(fs.readfile(p + '/brightness') ?? '0') };
		for (let k in LED_EXTRA) {
			let v = fs.readfile(p + '/' + k);
			if (v != null) s[k] = trim(v);
		}
		out[replace(p, /^.*\//, '')] = s;
	}
	return out;
}

function led_restore(saved) {
	for (let name, s in saved) {
		let p = '/sys/class/leds/' + name;
		if (!fs.stat(p)) continue;
		fs.writefile(p + '/trigger', s.trigger);
		if (s.trigger == 'none') { fs.writefile(p + '/brightness', s.brightness); continue; }
		// Trigger settings (netdev's device and link/tx/rx, timer delays…)
		// appear once the trigger is set.
		for (let k in LED_EXTRA)
			if (s[k] != null && fs.stat(p + '/' + k)) fs.writefile(p + '/' + k, s[k]);
	}
}

function lights(on) {
	let c = core.cursor();
	let was_off = c.get('doorman', 'main', 'lights_off') == '1';
	c.set('doorman', 'main', 'lights_off', on ? '0' : '1');
	c.commit('doorman');
	// A fixed colour chosen in the app replaces the router's status script.
	let rgb = require('doorman.rgb');
	let fixed = length(filter(rgb.status().groups, (g) => g.mode != 'auto')) > 0;
	let script = fs.stat('/etc/init.d/ledstatus') && !fixed;
	if (fs.stat('/etc/init.d/ledstatus') && !on) system('/etc/init.d/ledstatus stop');
	if (on) {
		let saved = core.read_json(LED_SAVED, null);
		if (saved) { led_restore(saved); fs.unlink(LED_SAVED); }
		system('/etc/init.d/led restart >/dev/null 2>&1');
		if (script) system('/etc/init.d/ledstatus restart >/dev/null 2>&1');
		rgb.reapply();
	} else {
		if (!was_off) { core.ensure_dir('/etc/doorman'); core.write_json(LED_SAVED, led_snapshot()); }
		for (let p in fs.glob('/sys/class/leds/*')) {
			fs.writefile(p + '/trigger', 'none');
			fs.writefile(p + '/brightness', '0');
		}
	}
	port_lights(on);
	core.event('lights', { on });
	return { ok: true };
}

// --- LuCI without typing the password: a login session made by the router.
// Grants the same access as a root login and expires after an hour idle.
function luci_session() {
	let s = ubus_json('session', 'create', { timeout: 3600 });
	let sid = s?.ubus_rpc_session;
	if (!sid) return { error: 'could not create session' };
	let groups = [];
	for (let f in fs.glob('/usr/share/rpcd/acl.d/*.json'))
		for (let k in keys(core.read_json(f, {})))
			push(groups, [k, 'read'], [k, 'write']);
	ubus_json('session', 'grant', { ubus_rpc_session: sid, scope: 'access-group', objects: groups });
	for (let g in [['ubus', '*'], ['uci', 'read'], ['uci', 'write'], ['file', 'read'], ['file', 'write'],
	               ['file', 'list'], ['file', 'exec'], ['cgi-io', 'upload'], ['cgi-io', 'download']])
		ubus_json('session', 'grant', { ubus_rpc_session: sid, scope: g[0], objects: [['*', g[1]]] });
	ubus_json('session', 'set', { ubus_rpc_session: sid, values: {
		username: 'root', token: trim(core.sh("head -c 16 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'")),
	} });
	system(sprintf("logger -t doorman 'LuCI session opened from the app'"));
	return { ok: true, sid, cookie: 'sysauth_http' };
}

// --- Firmware (needs owut, the OpenWrt upgrade tool) ---

function firmware_check() {
	if (!fs.stat('/usr/bin/owut')) return { available: false, install: 'owut' };
	let out = core.sh('owut check 2>&1');
	let cur = match(out, /Version-from\s+(\S+)/), to = match(out, /Version-to\s+(\S+)/);
	return {
		available: true,
		current: cur?.[1] ?? info().version, latest: to?.[1] ?? '',
		up_to_date: !!match(out, /up-to-date|no changes|not necessary/i) || (cur?.[1] && cur[1] == to?.[1]),
		details: substr(out, -1500),
	};
}

function firmware_upgrade() {
	if (!fs.stat('/usr/bin/owut')) return { error: 'owut not installed' };
	core.ensure_dir(core.RUN);
	require('doorman.alerts').mark_planned('upgrade');
	core.event('upgrade', { status: 'started' });
	system('(owut upgrade --force-refresh --yes > /tmp/doorman/upgrade.log 2>&1) </dev/null >/dev/null 2>&1 &');
	return { ok: true };
}

function firmware_log() {
	return { log: substr(fs.readfile(core.RUN + '/upgrade.log') ?? '', -3000) };
}

// --- Backup / restore of all settings ---

function backup() {
	let f = core.RUN + '/backup.tar.gz';
	core.ensure_dir(core.RUN);
	system('sysupgrade -b ' + f + ' >/dev/null 2>&1');
	let data = fs.readfile(f);
	fs.unlink(f);
	if (!data) return { error: 'backup failed' };
	return { ok: true, name: sprintf('backup-%s-%s.tar.gz', info().hostname, trim(core.sh("date +%F"))), b64: b64enc(data) };
}

function restore(b64) {
	let data = b64dec(b64 ?? '');
	if (!data || length(data) < 100) return { error: 'empty backup' };
	let f = core.RUN + '/restore.tar.gz';
	fs.writefile(f, data);
	if (system('tar -tzf ' + f + ' >/dev/null 2>&1') != 0) { fs.unlink(f); return { error: 'not a valid backup file' }; }
	require('doorman.alerts').mark_planned('restore');
	core.event('restore', {});
	system(`(sleep 2; sysupgrade -r ${f} && reboot) >/dev/null 2>&1 </dev/null &`);
	return { ok: true, rebooting: true };
}

const ALLOWED_PKGS = ['etherwake', 'mdio-tools', 'owut', 'curl', 'qrencode', 'nlbwmon', 'sqm-scripts', 'ttyd', 'adguardhome'];

function install(name) {
	if (!(name in ALLOWED_PKGS)) return { error: 'package not allowed' };
	if (name == 'nlbwmon' && core.small())
		return { error: 'data-usage counting is off in small-router mode (not enough RAM/flash)' };
	return core.pkg_install(name);
}

return {
	info, wan_status, temperature, reboot, leds, led_set, lights, port_lights, luci_session,
	firmware_check, firmware_upgrade, firmware_log, backup, restore, install,
};
