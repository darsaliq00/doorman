// Doorman colour light: routers whose front light is three LEDs (red, green
// and blue, e.g. red:status, green:status, blue:status) can show 8 colours by
// mixing them. "auto" gives the light back to the router: its own status
// script (/etc/init.d/ledstatus, if there is one) or OpenWrt's LED settings.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const L = '/sys/class/leds/';
const COLORS = {
	off: [0, 0, 0], red: [1, 0, 0], green: [0, 1, 0], blue: [0, 0, 1],
	yellow: [1, 1, 0], purple: [1, 0, 1], cyan: [0, 1, 1], white: [1, 1, 1],
};

// Groups of LEDs named "<colour>:<function>" that have red, green and blue.
function groups() {
	let by = {};
	for (let p in fs.glob(L + '*')) {
		let m = match(fs.basename(p), /^(red|green|blue):(.+)$/s);
		if (m) { by[m[2]] ??= {}; by[m[2]][m[1]] = fs.basename(p); }
	}
	let out = [];
	for (let fn, g in by)
		if (g.red && g.green && g.blue) push(out, { name: fn, leds: g });
	return out;
}

function sid(fn) { return 'rgb_' + replace(fn, /[^A-Za-z0-9_]/g, '_'); }

function current(g) {
	let on = (c) => +(trim(fs.readfile(L + g.leds[c] + '/brightness') ?? '0')) > 0;
	let v = [on('red') ? 1 : 0, on('green') ? 1 : 0, on('blue') ? 1 : 0];
	for (let k, rgb in COLORS) if (rgb[0] == v[0] && rgb[1] == v[1] && rgb[2] == v[2]) return k;
	return 'off';
}

// --- "Status" mode: a colour for each state of the internet connection ---
//   ok      internet works
//   noinet  WAN is up but nothing on the internet answers (last health minute)
//   down    no WAN / no gateway
// The bad states blink if their colour can (see can_blink). Checked by the
// watch loop every few seconds.
const STATUS_DEFAULT = { ok: 'green', noinet: 'yellow', down: 'red' };
const STATUS_FILE = core.RUN + '/rgb_status';

function net_state() {
	let w = require('doorman.system').wan_status();
	if (!w.up) return 'down';
	let h = core.parse_json(trim(core.sh('tail -n 1 ' + core.RUN + '/health.jsonl 2>/dev/null')), null);
	// A check counts until the next one is due (small routers check less often).
	let fresh = (h?.every ?? 1) * 60 + 120;
	if (h && core.now() - (h.time ?? 0) < fresh && (h.net?.sent ?? 0) > 0 && h.net.lost >= h.net.sent) return 'noinet';
	return 'ok';
}

function status_color(c, g, state) {
	return c.get('doorman', sid(g.name), 's_' + state) ?? STATUS_DEFAULT[state];
}

// Every LED blinks on a timer of its own, so two of them don't stay together:
// blinking yellow (red + green) would show red, green and yellow in turn. Only
// the colours of a single LED can blink; mixed ones stay on.
function can_blink(color) { return length(filter(COLORS[color] ?? [], (on) => on)) == 1; }

function status() {
	let c = core.cursor();
	return {
		groups: map(groups(), (g) => ({
			name: g.name,
			mode: c.get('doorman', sid(g.name), 'color') ?? 'auto',
			blink: c.get('doorman', sid(g.name), 'blink') == '1',
			showing: current(g),
			status: { ok: status_color(c, g, 'ok'), noinet: status_color(c, g, 'noinet'), down: status_color(c, g, 'down') },
		})),
		colors: keys(COLORS),
		blinks: filter(keys(COLORS), can_blink),
		auto_script: !!fs.stat('/etc/init.d/ledstatus'),
	};
}

function show(g, color, blink) {
	let rgb = COLORS[color] ?? COLORS.off;
	let i = 0;
	blink = blink && can_blink(color);
	for (let c in ['red', 'green', 'blue']) {
		let p = L + g.leds[c];
		if (rgb[i++] && blink) {
			fs.writefile(p + '/trigger', 'timer');
			fs.writefile(p + '/delay_on', '700');
			fs.writefile(p + '/delay_off', '700');
		} else {
			fs.writefile(p + '/trigger', 'none');
			fs.writefile(p + '/brightness', rgb[i - 1] ? '1' : '0');
		}
	}
}

// The router's own status script would fight a fixed colour: pause it.
function auto_script(run) {
	if (!fs.stat('/etc/init.d/ledstatus')) return;
	system(run ? '/etc/init.d/ledstatus enable; /etc/init.d/ledstatus start'
	           : '/etc/init.d/ledstatus stop; /etc/init.d/ledstatus disable');
}

// Show each status-mode light for the current state (only when it changed, unless forced).
function tick(force) {
	let c = core.cursor();
	if (c.get('doorman', 'main', 'lights_off') == '1') return;
	let gs = filter(groups(), (g) => c.get('doorman', sid(g.name), 'color') == 'status');
	if (!length(gs)) return;
	let state = net_state();
	if (!force && trim(fs.readfile(STATUS_FILE) ?? '') == state) return;
	core.ensure_dir(core.RUN);
	fs.writefile(STATUS_FILE, state);
	for (let g in gs) show(g, status_color(c, g, state), state != 'ok');
}

// color: auto, one of COLORS, or "status" with f = { ok, noinet, down } colours.
function set(name, color, blink, f) {
	let g = null;
	for (let x in groups()) if (x.name == name) g = x;
	if (!g) return { error: 'no colour light called ' + name };
	let c = core.cursor();
	if (color == 'status') {
		for (let s in keys(STATUS_DEFAULT))
			if (!((f?.[s] ?? STATUS_DEFAULT[s]) in keys(COLORS))) return { error: 'colour must be one of ' + join(', ', keys(COLORS)) };
		c.set('doorman', sid(name), 'rgb');
		c.set('doorman', sid(name), 'color', 'status');
		c.set('doorman', sid(name), 'blink', '0');
		for (let s in keys(STATUS_DEFAULT)) c.set('doorman', sid(name), 's_' + s, f?.[s] ?? STATUS_DEFAULT[s]);
		c.commit('doorman');
		auto_script(false);
		tick(true);
		return { ok: true, mode: 'status' };
	}
	for (let s in keys(STATUS_DEFAULT)) c.delete('doorman', sid(name), 's_' + s);
	if (color == 'auto') {
		c.delete('doorman', sid(name));
		c.commit('doorman');
		let fixed = filter(groups(), (x) => c.get('doorman', sid(x.name), 'color'));
		if (!length(fixed)) auto_script(true);
		system('/etc/init.d/led restart >/dev/null 2>&1');
		return { ok: true, mode: 'auto' };
	}
	if (!(color in keys(COLORS))) return { error: 'colour must be one of ' + join(', ', keys(COLORS)) };
	c.set('doorman', sid(name), 'rgb');
	c.set('doorman', sid(name), 'color', color);
	c.set('doorman', sid(name), 'blink', blink && can_blink(color) ? '1' : '0');
	c.commit('doorman');
	auto_script(false);
	show(g, color, !!blink);
	return { ok: true, mode: color };
}

// At start-up and after "all lights on": put fixed colours back.
function reapply() {
	let c = core.cursor();
	if (c.get('doorman', 'main', 'lights_off') == '1') return;
	for (let g in groups()) {
		let color = c.get('doorman', sid(g.name), 'color');
		if (color && color != 'status') show(g, color, c.get('doorman', sid(g.name), 'blink') == '1');
	}
	tick(true);
}

return { status, set, reapply, tick, net_state, COLORS };
