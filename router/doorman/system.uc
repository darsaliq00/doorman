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
		// router, ap (access point) or switch
		mode: require('doorman.mode').status().mode,
		time: core.now(),
	};
}

// Take Doorman off the router (owner only, after the app's confirmation):
// its firewall rules, API server and service go, so every device has normal
// internet again. Runs a few seconds later so this answer still reaches the
// app. purge: also delete the device list, settings, token and activity log.
function uninstall(purge) {
	core.event('uninstall', { purge: !!purge });
	let rm_pkg = fs.stat('/usr/bin/apk') ? 'apk del doorman' : 'opkg remove doorman';
	let installed = core.pkg_installed('doorman');
	let cmd = installed ? rm_pkg : 'sh /usr/share/doorman/uninstall.sh';
	if (purge) cmd += '; rm -f /etc/config/doorman; rm -rf /etc/doorman /tmp/doorman';
	system('(sleep 3; ' + cmd + ') >/tmp/doorman-uninstall.log 2>&1 </dev/null &');
	return { ok: true, package: installed, purge: !!purge };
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
//
// owut builds a new firmware image with every installed package that is in
// OpenWrt's repositories, so those survive an upgrade by themselves. Packages
// from elsewhere (Doorman itself, themes from GitHub) make owut refuse to
// build. They are left out of the build, listed in /etc/doorman (kept across
// the upgrade) and installed again from their GitHub releases on the first
// boot of the new firmware.

const REINSTALL_LIST = '/etc/doorman/reinstall.list';
const REINSTALL_SH = '/etc/doorman/reinstall.sh';
const REINSTALL_LOG = '/etc/doorman/reinstall.log';
const RC_MARK = '# doorman-reinstall';
const UPGRADE_LOG = core.RUN + '/upgrade.log';
const UPGRADE_RC = core.RUN + '/upgrade.rc';     // owut's exit code, once it has ended

// The upgrade started since the last boot. state: null (none), "running",
// "installing" (the image is being written, the router restarts by itself),
// "unchanged" (nothing newer) or "failed", with owut's own words in reason (an
// answer with "error" would count as a failed request).
function upgrade_state() {
	if (!fs.stat(UPGRADE_LOG)) return { state: null };
	// Look for the process first: once it's gone, the files no longer change.
	let running = length(trim(core.sh("pgrep -f '[o]wut upgrade'"))) > 0;
	let log = fs.readfile(UPGRADE_LOG) ?? '', rc = fs.readfile(UPGRADE_RC);
	if (match(log, /(^|\n)Installing [^\n]* and rebooting/)) {
		// Still here 10 minutes later: the router never restarted.
		let ended = fs.stat(UPGRADE_RC)?.mtime;
		if (running || ended == null || time() - ended < 600) return { state: 'installing' };
		return { state: 'failed', reason: 'the new firmware was built, but the router did not install it' };
	}
	if (running) return { state: 'running' };
	if (rc != null && trim(rc) == '0' && index(log, 'There are no changes to') >= 0) return { state: 'unchanged' };
	let errs = map(filter(split(log, '\n'), (l) => match(l, /^ERROR: /)), (l) => trim(substr(l, 7)));
	return { state: 'failed', reason: length(errs) ? substr(join('\n', errs), 0, 500) : 'the upgrade tool stopped without saying why' };
}

// Where packages outside OpenWrt's repositories come from.
const EXTRA_REPOS = {
	'doorman': 'darsaliq00/doorman',
	'luci-app-argon-config': 'jerrykuku/luci-app-argon-config',
};

function repo_for(name) {
	if (EXTRA_REPOS[name]) return EXTRA_REPOS[name];
	for (let t in require('doorman.pkgs').THIRD_PARTY) if (t.name == name) return t.repo;
	return null;
}

// "  name   1.2.3-r1   missing to-version" lines of owut check -v.
function outside_pkgs(out) {
	let names = [];
	for (let line in split(out, '\n')) {
		let m = match(line, /^\s+(\S+)\s+\S+\s+missing to-version/);
		if (m) push(names, m[1]);
	}
	return names;
}

function owut_check(removed) {
	let r = length(removed) ? ' -r ' + core.shq(join(',', removed)) : '';
	return core.sh('nice -n 19 owut check -v' + r + ' 2>&1');
}

function firmware_check() {
	if (!fs.stat('/usr/bin/owut')) return { available: false, install: 'owut' };
	let out = owut_check([]);
	let outside = outside_pkgs(out);
	if (length(outside)) out = owut_check(outside);
	let cur = match(out, /Version-from\s+(\S+)/), to = match(out, /Version-to\s+(\S+)/);
	let blocked = match(out, /Checks reveal errors|ERROR: [^\n]*/);
	// Packages from OpenWrt's repositories (AdGuard Home, Tailscale, ...) go
	// into the new firmware itself, so they need no putting back: list the
	// ones a person would recognise (not libraries or kernel modules).
	let users = match(out, /User-installed\s+([0-9]+)/);
	let list = split(trim(core.sh('nice -n 19 owut list 2>/dev/null' + (length(outside) ? ' -r ' + core.shq(join(',', outside)) : '') + ' | tail -n 1')), /\s+/);
	let kept = filter(list, (n) => length(n) && !match(n, /^-|^(kmod-|lib|ucode-mod-|rpcd-mod-|luci-lib-|luci-mod-|luci-proto-|uhttpd-mod-|collectd-mod-)/) &&
		!(n in outside) && !(n in ['busybox', 'ubus', 'ubusd', 'ubox', 'procd', 'procd-seccomp', 'rpcd', 'jshn', 'jsonfilter', 'fwtool',
			'getrandom', 'usign', 'openwrt-keyring', 'zlib', 'cgi-io', 'hostapd-common', 'mtd', 'uci', 'ucode', 'fstools', 'fit-check-sign']));
	return {
		kept_count: users ? +users[1] : null,
		kept,
		available: true,
		current: cur?.[1] ?? info().version, latest: to?.[1] ?? '',
		up_to_date: !!match(out, /up-to-date|no changes|not necessary/i) || (cur?.[1] && cur[1] == to?.[1]),
		blocked: blocked ? trim(match(out, /ERROR: [^\n]*/)?.[0] ?? blocked[0]) : null,
		outside: map(outside, (n) => ({ name: n, reinstall: !!repo_for(n) })),
		last_reinstall: fs.stat(REINSTALL_LOG) ? substr(fs.readfile(REINSTALL_LOG), -1500) : null,
		last_upgrade: upgrade_state(),
		details: substr(out, -1500),
	};
}

// Runs from /etc/rc.local on each boot until it has put everything back.
const REINSTALL_SCRIPT = '#!/bin/sh\n' +
	'# Doorman: install again the packages a firmware upgrade left out\n' +
	'# (they are not in OpenWrt\'s repositories). Lines of reinstall.list: name repo\n' +
	'LIST=/etc/doorman/reinstall.list\n' +
	'LOG=/etc/doorman/reinstall.log\n' +
	'T=/tmp/doorman-reinstall\n' +
	'[ -s "$LIST" ] || exit 0\n' +
	'# Already installed (no upgrade happened yet, or done before)? Nothing to do.\n' +
	'have() { if command -v apk >/dev/null; then apk info -e "$1" >/dev/null 2>&1; else opkg list-installed "$1" 2>/dev/null | grep -q .; fi; }\n' +
	'missing=0; while read -r n r; do have "$n" || missing=1; done < "$LIST"\n' +
	'if [ $missing = 0 ]; then rm -f "$LIST"; sed -i "/doorman-reinstall/d" /etc/rc.local; exit 0; fi\n' +
	'exec >> "$LOG" 2>&1\n' +
	'echo "== $(date) putting back packages after the firmware upgrade"\n' +
	'fetch() { if command -v curl >/dev/null; then curl -fsSL -m 120 ${3:+-H "Accept: $3"} -o "$2" "$1"; else uclient-fetch -q -T 60 ${3:+--header="Accept: $3"} -O "$2" "$1"; fi; }\n' +
	'n=0; until fetch https://api.github.com/zen /tmp/.dm-zen; do n=$((n+1)); [ $n -gt 90 ] && { echo "no internet after 15 minutes, trying again next boot"; exit 1; }; sleep 10; done\n' +
	'if command -v apk >/dev/null; then MGR=apk; EXT=.apk; apk update >/dev/null 2>&1; else MGR=opkg; EXT=_all.ipk; opkg update >/dev/null 2>&1; fi\n' +
	'mkdir -p "$T"; fail=0\n' +
	'# A theme\'s install script makes itself the LuCI theme: keep the one chosen before.\n' +
	'theme=$(uci -q get luci.main.mediaurlbase)\n' +
	'while read -r name repo; do\n' +
	'	have "$name" && { echo "$name: already installed"; continue; }\n' +
	'	[ -n "$repo" ] || { echo "$name: not in OpenWrt\'s repositories and no known source, install it yourself"; continue; }\n' +
	'	fetch "https://api.github.com/repos/$repo/releases/latest" "$T/rel.json" || { echo "$name: GitHub lookup failed"; fail=1; continue; }\n' +
	'	i=0; url=""\n' +
	'	while a=$(jsonfilter -i "$T/rel.json" -e "@.assets[$i].name" 2>/dev/null); do\n' +
	'		case "$a" in "$name"[-_][0-9]*"$EXT") url=$(jsonfilter -i "$T/rel.json" -e "@.assets[$i].url"); f="$T/$a"; break;; esac\n' +
	'		i=$((i+1))\n' +
	'	done\n' +
	'	[ -n "$url" ] || { echo "$name: no $MGR package in the latest release of $repo"; continue; }\n' +
	'	fetch "$url" "$f" application/octet-stream || { echo "$name: download failed"; fail=1; continue; }\n' +
	'	if [ $MGR = apk ]; then ' + core.apk_file() + '"$f"; else opkg install "$f"; fi && echo "$name: installed again" || { echo "$name: install failed"; fail=1; }\n' +
	'done < "$LIST"\n' +
	'rm -rf "$T"\n' +
	'if [ -n "$theme" ] && [ -d "/www$theme" ]; then uci set luci.main.mediaurlbase="$theme"; uci commit luci; fi\n' +
	'if [ $fail = 0 ]; then rm -f "$LIST"; sed -i "/doorman-reinstall/d" /etc/rc.local; echo "== done"; else echo "== some failed, trying again next boot"; fi\n';

function prepare_reinstall(outside) {
	core.ensure_dir('/etc/doorman');
	fs.writefile(REINSTALL_LIST, join('', map(outside, (n) => n + ' ' + (repo_for(n) ?? '') + '\n')));
	fs.writefile(REINSTALL_SH, REINSTALL_SCRIPT);
	fs.unlink(REINSTALL_LOG);
	// /etc/doorman and /etc/rc.local are kept across the upgrade.
	let keep = fs.readfile('/etc/sysupgrade.conf') ?? '';
	let kl = map(split(keep, '\n'), (l) => trim(l));
	if (!('/etc/doorman/' in kl) && !('/etc/doorman' in kl))
		fs.writefile('/etc/sysupgrade.conf', keep + (length(keep) && substr(keep, -1) != '\n' ? '\n' : '') + '/etc/doorman/\n');
	let rc = fs.readfile('/etc/rc.local') ?? 'exit 0\n';
	if (index(rc, RC_MARK) < 0) {
		let line = '[ -f ' + REINSTALL_SH + ' ] && (sh ' + REINSTALL_SH + ' &) ' + RC_MARK;
		// Before the final "exit 0", or at the end.
		let ls = split(rc, '\n'), at = -1;
		for (let i, l in ls) if (trim(l) == 'exit 0') at = i;
		if (at >= 0) { splice(ls, at, 0, line); rc = join('\n', ls); }
		else rc += (substr(rc, -1) == '\n' ? '' : '\n') + line + '\n';
		fs.writefile('/etc/rc.local', rc);
	}
}

function firmware_upgrade() {
	if (!fs.stat('/usr/bin/owut')) return { error: 'owut not installed' };
	if (upgrade_state().state in ['running', 'installing']) return { error: 'a firmware upgrade is already running' };
	core.ensure_dir(core.RUN);
	let outside = outside_pkgs(owut_check([]));
	let r = '';
	if (length(outside)) {
		prepare_reinstall(outside);
		r = ' -r ' + core.shq(join(',', outside));
	}
	require('doorman.alerts').mark_planned('upgrade');
	core.event('upgrade', { status: 'started', outside });
	fs.unlink(UPGRADE_RC);
	fs.writefile(UPGRADE_LOG, '');
	// owut asks nothing. When it ends without installing, no restart follows:
	// take back the planned-restart marker and the list of packages to put back.
	system('(owut upgrade' + r + ' > ' + UPGRADE_LOG + ' 2>&1; echo $? > ' + UPGRADE_RC + '; ' +
		'grep -q "^Installing .* and rebooting" ' + UPGRADE_LOG + ' || { rm -f /etc/doorman/planned_reboot ' + REINSTALL_LIST + '; ' +
		'logger -t doorman "firmware upgrade ended without installing"; }) </dev/null >/dev/null 2>&1 &');
	return { ok: true, reinstall: outside };
}

function firmware_log() {
	return { log: substr(fs.readfile(UPGRADE_LOG) ?? '', -3000), ...upgrade_state() };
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

const ALLOWED_PKGS = ['etherwake', 'mdio-tools', 'owut', 'curl', 'openssl-util', 'qrencode', 'nlbwmon', 'sqm-scripts', 'ttyd', 'adguardhome'];

function install(name) {
	if (!(name in ALLOWED_PKGS)) return { error: 'package not allowed' };
	if (name == 'nlbwmon' && core.small())
		return { error: 'data-usage counting is off in small-router mode (not enough RAM/flash)' };
	return core.pkg_install(name);
}

return {
	uninstall,
	info, wan_status, temperature, reboot, leds, led_set, lights, port_lights, luci_session,
	firmware_check, firmware_upgrade, firmware_log, prepare_reinstall, backup, restore, install,
};
