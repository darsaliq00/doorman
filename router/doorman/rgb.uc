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
		let m = match(fs.basename(p), /^(red|green|blue):(.+)$/);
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

function status() {
	let c = core.cursor();
	return {
		groups: map(groups(), (g) => ({
			name: g.name,
			mode: c.get('doorman', sid(g.name), 'color') ?? 'auto',
			blink: c.get('doorman', sid(g.name), 'blink') == '1',
			showing: current(g),
		})),
		colors: keys(COLORS),
		auto_script: !!fs.stat('/etc/init.d/ledstatus'),
	};
}

function show(g, color, blink) {
	let rgb = COLORS[color] ?? COLORS.off;
	let i = 0;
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

function set(name, color, blink) {
	let g = null;
	for (let x in groups()) if (x.name == name) g = x;
	if (!g) return { error: 'no colour light called ' + name };
	let c = core.cursor();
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
	c.set('doorman', sid(name), 'blink', blink ? '1' : '0');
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
		if (color) show(g, color, c.get('doorman', sid(g.name), 'blink') == '1');
	}
}

return { status, set, reapply, COLORS };
