// Doorman scheduled actions (like TR-069's scheduled tasks): a weekly reboot,
// guest WiFi off at night, a weekly lag test… Kept in /etc/config/doorman
// (config schedule) and run by cron. One with a date runs once and is gone.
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

// A day (YYYY-MM-DD) and a time (HH:MM) on the router's clock, or 0.
function when(date, time) {
	let d = match('' + date, /^(20[0-9][0-9])-(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$/s), t = split('' + time, ':');
	if (!d) return 0;
	let at = timelocal({ year: +d[1], mon: +d[2], mday: +d[3], hour: int(t[0], 10), min: int(t[1], 10), sec: 0, isdst: -1 });
	// 31 February is not a day.
	return at && localtime(at).mday == int(d[3], 10) ? at : 0;
}

function list() {
	let out = [];
	core.cursor().foreach('doorman', 'schedule', (s) => {
		push(out, { id: s['.name'], action: s.action, title: ACTIONS[s.action] ?? s.action,
			time: s.time, days: s.date ? '' : s.days ?? '1234567', enabled: s.enabled != '0',
			...(s.date ? { date: s.date, missed: core.now() > when(s.date, s.time) + 600 } : {}) });
	});
	sort(out, (a, b) => (a.date ?? '0') + a.time < (b.date ?? '0') + b.time ? -1 : 1);
	// An access point has no internet connection of its own to reconnect, and a
	// switch only restarts.
	let can = { ...ACTIONS };
	if (require('doorman.mode').behind()) for (let a in ['wan_reconnect', 'speed_test']) delete can[a];
	if (require('doorman.mode').status().mode == 'switch') can = { reboot: ACTIONS.reboot };
	if (core.small()) delete can.speed_test;
	// once: this router can run one on a date.
	return { schedules: out, actions: can, once: true };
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
		if (s.date) {
			let d = split(s.date, '-');
			push(block, sprintf('%d %d %d %d * /usr/bin/doorman schedule-run %s', int(hm[1], 10), int(hm[0], 10), int(d[2], 10), int(d[1], 10), s.id));
			continue;
		}
		// Doorman days: 1=Mon … 7=Sun; cron: 0=Sun … 6=Sat.
		let dow = join(',', map(split(s.days, ''), (d) => d == '7' ? '0' : d));
		push(block, sprintf('%d %d * * %s /usr/bin/doorman schedule-run %s', +hm[1], +hm[0], dow, s.id));
	}
	push(block, END);
	fs.writefile(CRON, join('\n', [...keep, ...block]) + '\n');
	system('/etc/init.d/cron enable >/dev/null 2>&1; /etc/init.d/cron restart >/dev/null 2>&1');
}

// date: run once on that day, instead of every week on those days.
function add(action, time, days, date) {
	if (!ACTIONS[action]) return { error: 'unknown action' };
	if (!match('' + time, /^([01][0-9]|2[0-3]):[0-5][0-9]$/s)) return { error: 'time must be HH:MM' };
	days = replace('' + (days ?? '1234567'), /[^1-7]/g, '');
	if (date) {
		let at = when(date, time);
		if (!at) return { error: 'bad date' };
		if (at <= core.now()) return { error: 'that time is over already on the router\'s clock' };
	}
	else if (!length(days)) return { error: 'pick at least one day' };
	let c = core.cursor();
	let id = 's_' + trim(core.sh("head -c 4 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'"));
	c.set('doorman', id, 'schedule');
	c.set('doorman', id, 'action', action);
	c.set('doorman', id, 'time', time);
	if (date) c.set('doorman', id, 'date', date); else c.set('doorman', id, 'days', days);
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
	let c = core.cursor(), a = c.get('doorman', id, 'action'), date = c.get('doorman', id, 'date');
	if (!a) return { error: 'no such schedule' };
	if (date) {
		// cron knows no years.
		let t = localtime();
		if (date != sprintf('%04d-%02d-%02d', t.year, t.mon, t.mday)) return { error: 'not today' };
		// Gone before it runs: a restart in between must not run it again. Its
		// line in the crontab does nothing without it; the file is tidied in the
		// background, because that restarts cron, which runs this.
		c.delete('doorman', id);
		c.commit('doorman');
		system('(sleep 20; /usr/bin/doorman schedule-tidy) >/dev/null 2>&1 </dev/null &');
	}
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
