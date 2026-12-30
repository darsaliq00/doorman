// Doorman scheduled actions (like TR-069's scheduled tasks): a weekly reboot,
// guest WiFi off at night, a weekly lag test… Kept in /etc/config/doorman
// (config schedule) and run by cron.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const CRON = '/etc/crontabs/root';
const BEGIN = '# doorman schedules: begin (managed by the Doorman app)';
const END = '# doorman schedules: end';

const ACTIONS = {
	reboot:     'Restart the router',
	wan_reconnect: 'Reconnect the internet',
	wifi_off:   'Turn WiFi off',
	wifi_on:    'Turn WiFi on',
	guest_on:   'Turn guest WiFi on',
	guest_off:  'Turn guest WiFi off',
	bloat_test: 'Run the lag test',
	speed_test: 'Run the speed test',
	game_on:    'Game mode on',
	game_off:   'Game mode off',
	lights_off: 'Router lights off',
	lights_on:  'Router lights on',
};

function list() {
	let out = [];
	core.cursor().foreach('doorman', 'schedule', (s) => {
		push(out, { id: s['.name'], action: s.action, title: ACTIONS[s.action] ?? s.action,
			time: s.time, days: s.days ?? '1234567', enabled: s.enabled != '0' });
	});
	sort(out, (a, b) => a.time < b.time ? -1 : 1);
	// An access point has no internet connection of its own to reconnect, and a
	// switch only restarts.
	let can = { ...ACTIONS };
	if (require('doorman.mode').behind()) for (let a in ['wan_reconnect', 'speed_test']) delete can[a];
	if (require('doorman.mode').status().mode == 'switch') can = { reboot: ACTIONS.reboot };
	if (core.small()) delete can.speed_test;
	return { schedules: out, actions: can };
}

// Rewrite Doorman's block in root's crontab and restart cron.
function write_cron() {
	let keep = [];
	let inside = false;
	for (let line in split(fs.readfile(CRON) ?? '', '\n')) {
		if (line == BEGIN) { inside = true; continue; }
		if (line == END) { inside = false; continue; }
		if (!inside && length(line)) push(keep, line);
	}
	let block = [BEGIN];
	for (let s in list().schedules) {
		if (!s.enabled) continue;
		let hm = split(s.time, ':');
		// Doorman days: 1=Mon … 7=Sun; cron: 0=Sun … 6=Sat.
		let dow = join(',', map(split(s.days, ''), (d) => d == '7' ? '0' : d));
		push(block, sprintf('%d %d * * %s /usr/bin/doorman schedule-run %s', +hm[1], +hm[0], dow, s.id));
	}
	push(block, END);
	fs.writefile(CRON, join('\n', [...keep, ...block]) + '\n');
	system('/etc/init.d/cron enable >/dev/null 2>&1; /etc/init.d/cron restart >/dev/null 2>&1');
}

function add(action, time, days) {
	if (!ACTIONS[action]) return { error: 'unknown action' };
	if (!match('' + time, /^([01][0-9]|2[0-3]):[0-5][0-9]$/s)) return { error: 'time must be HH:MM' };
	days = replace('' + (days ?? '1234567'), /[^1-7]/g, '');
	if (!length(days)) return { error: 'pick at least one day' };
	let c = core.cursor();
	let id = 's_' + trim(core.sh("head -c 4 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'"));
	c.set('doorman', id, 'schedule');
	c.set('doorman', id, 'action', action);
	c.set('doorman', id, 'time', time);
	c.set('doorman', id, 'days', days);
	c.set('doorman', id, 'enabled', '1');
	c.commit('doorman');
	write_cron();
	return { ok: true, id };
}

function del(id) {
	let c = core.cursor();
	if (c.get('doorman', id) != 'schedule') return { error: 'no such schedule' };
	c.delete('doorman', id);
	c.commit('doorman');
	write_cron();
	return { ok: true };
}

function set_enabled(id, on) {
	let c = core.cursor();
	if (c.get('doorman', id) != 'schedule') return { error: 'no such schedule' };
	c.set('doorman', id, 'enabled', on ? '1' : '0');
	c.commit('doorman');
	write_cron();
	return { ok: true };
}

// Run by cron.
function run(id) {
	let a = core.cursor().get('doorman', id, 'action');
	if (!a) return { error: 'no such schedule' };
	core.event('schedule', { action: a, title: ACTIONS[a] });
	switch (a) {
	case 'reboot':
		require('doorman.alerts').mark_planned('schedule');
		system('(sleep 3; reboot) >/dev/null 2>&1 </dev/null &');
		break;
	case 'wan_reconnect': {
		let r = require('doorman.internet').reconnect();
		if (r.error) return r;
		break;
	}
	case 'wifi_off':   system('wifi down >/dev/null 2>&1'); break;
	case 'wifi_on':    system('wifi up >/dev/null 2>&1'); break;
	case 'guest_on':   if (!require('doorman.holiday').on()) require('doorman.wifi').guest_enable(true); break;
	case 'guest_off':  require('doorman.wifi').guest_enable(false); break;
	case 'bloat_test': require('doorman.bloat').test(false); break;
	case 'speed_test': {
		let r = require('doorman.diag').speedtest(false, true);
		if (r.error) return r;
		break;
	}
	case 'game_on':    require('doorman.game').set(true); break;
	case 'game_off':   require('doorman.game').set(false); break;
	case 'lights_off': require('doorman.system').lights(false); break;
	case 'lights_on':  require('doorman.system').lights(true); break;
	}
	return { ok: true };
}

return { list, add, del, set_enabled, run, write_cron, ACTIONS };
