// Doorman router alerts, checked by the watch loop once a minute:
//   unexpected_reboot   the router started without being told to (power cut, crash)
//   temp_high / temp_ok running hot for 5 minutes / cooled down
//   wan_ip              the internet address changed
//   login               someone logged in over SSH or to LuCI
//   flash_low           almost no free flash left
//   firmware_available  a new OpenWrt release is available (checked daily)
// Each becomes an event, so the app can alert (and the user can mute kinds).
'use strict';

let fs = require('fs');
let core = require('doorman.core');
let sys = require('doorman.system');

const STATE = core.RUN + '/alerts.json';
const PLANNED = '/etc/doorman/planned_reboot';
const HOT = 85, COOL = 80, HOT_MINUTES = 5;
const FLASH_LOW_KB = 1024;
const FW_EVERY = 86400;
const FW_MIN_MEM_MB = 160;

function mem_available_mb() {
	let m = match(fs.readfile('/proc/meminfo') ?? '', /MemAvailable:\s+([0-9]+)/);
	return m ? +m[1] / 1024 : 0;
}

// Restarts started from the app or by an upgrade leave a marker first.
function mark_planned(why) {
	core.ensure_dir('/etc/doorman');
	fs.writefile(PLANNED, why ?? 'app');
}

function uptime() { return +(split(fs.readfile('/proc/uptime') ?? '0', ' ')[0]); }

// Once per boot, when the watch loop starts.
function boot_check() {
	let flag = core.RUN + '/boot_checked';
	if (fs.stat(flag) || uptime() > 900) return;   // a service restart, not a boot
	core.ensure_dir(core.RUN);
	fs.writefile(flag, '1');
	let planned = !!fs.stat(PLANNED);
	if (planned) fs.unlink(PLANNED);
	// Raises unexpected_reboot once the clock is right, with how long it was off.
	require('doorman.outages').started(planned);
}

function free_flash_kb() {
	let f = split(replace(trim(core.sh('df -k ' + core.disk() + ' 2>/dev/null | tail -1')), /\s+/g, ' '), ' ');
	return length(f) >= 4 && match(f[3], /^[0-9]+$/s) ? +f[3] : null;
}

// SSH (dropbear) and LuCI logins in the system log since the last check.
function logins(st) {
	let out = [];
	let seen = st.login_seen ?? {};
	let next = {};
	for (let line in split(core.sh('logread -l 400'), '\n')) {
		let m = match(line, /^(\S+ \S+ +[0-9]+ [0-9:]+ [0-9]+) .*dropbear\[([0-9]+)\]: (Password|Pubkey) auth succeeded for '([^']+)'.* from (\S+):[0-9]+$/s);
		let via = 'ssh', key, user, from;
		if (m) { key = m[1] + m[2]; user = m[4]; from = m[5]; }
		else {
			m = match(line, /^(\S+ \S+ +[0-9]+ [0-9:]+ [0-9]+) .*luci: accepted login on \S* for (\S+) from (\S+)/);
			if (!m) continue;
			via = 'luci'; key = m[1] + 'luci' + m[3]; user = m[2]; from = m[3];
		}
		next[key] = true;
		if (seen[key] || !st.login_init) continue;
		if (from in ['127.0.0.1', '::1']) continue;
		// One alert per place per hour, not one per login.
		let last = st.login_last ?? {};
		let k = via + ' ' + from;
		if (core.now() - (last[k] ?? 0) < 3600) continue;
		last[k] = core.now();
		st.login_last = last;
		push(out, { via, user, from });
	}
	st.login_seen = next;
	st.login_init = true;
	return out;
}

function check() {
	let st = core.read_json(STATE, {});
	let now = core.now();
	if (now - (st.last ?? 0) < 55) return;
	st.last = now;

	// Temperature
	let t = sys.temperature();
	if (t != null) {
		if (t >= HOT) st.hot = (st.hot ?? 0) + 1;
		else if (t < COOL) st.hot = 0;
		if ((st.hot ?? 0) >= HOT_MINUTES && !st.hot_alert) {
			st.hot_alert = true;
			core.event('temp_high', { celsius: t });
		} else if (st.hot_alert && t < COOL) {
			st.hot_alert = false;
			core.event('temp_ok', { celsius: t });
		}
	}

	// Internet (WAN) address
	let ip = sys.wan_status().ip ?? '';
	if (length(ip)) {
		if (st.wan_ip && st.wan_ip != ip) core.event('wan_ip', { old: st.wan_ip, new: ip });
		st.wan_ip = ip;
	}

	// Logins
	for (let l in logins(st)) core.event('login', l);

	// Monthly data limits, and game mode's device addresses.
	try { require('doorman.limits').check(); } catch (e) {}
	try { require('doorman.game').refresh(); } catch (e) {}

	// Flash space
	let free = free_flash_kb();
	if (free != null) {
		if (free < FLASH_LOW_KB && !st.flash_alert) { st.flash_alert = true; core.event('flash_low', { free_kb: free }); }
		else if (free > 2 * FLASH_LOW_KB) st.flash_alert = false;
	}

	// New firmware, once a day (first look 10 minutes after start). owut loads
	// the full package lists into memory: on a router short of memory that
	// can make the kernel kill pppd or netifd and take the internet down, so
	// the check is skipped unless plenty is free (or turned off:
	// uci set doorman.main.fw_check=0).
	if (!st.fw_next) st.fw_next = now + 600;
	if (now >= st.fw_next && !core.small() && fs.stat('/usr/bin/owut')) {
		st.fw_next = now + FW_EVERY;
		core.write_json(STATE, st);       // the check takes a while
		if (core.cursor().get('doorman', 'main', 'fw_check') == '0' || mem_available_mb() < FW_MIN_MEM_MB) {
			core.write_json(STATE, st);
			return;
		}
		let f = sys.firmware_check();
		if (f.available && !f.up_to_date && length(f.latest ?? '') && f.latest != st.fw_alerted) {
			st.fw_alerted = f.latest;
			core.event('firmware_available', { current: f.current, latest: f.latest });
		}
	}
	core.write_json(STATE, st);
}

return { check, boot_check, mark_planned };
