// Doorman device hints: what devices said about themselves when they asked for
// an address (written by hints.sh). The apps match them against their own
// table to tell phones, TVs, cameras and the rest apart; the router only
// passes them on, so its flash and RAM stay free.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const DIR = core.RUN + '/hints';
// What a person can say a device is. The apps have an icon for each.
const KINDS = ['phone', 'tablet', 'laptop', 'desktop', 'tv', 'speaker', 'camera', 'printer', 'console', 'watch', 'iot', 'router', 'server', 'other'];

function parse(txt) {
	let out = {};
	for (let line in split(txt ?? '', '\n')) {
		let m = match(line, /^(opts|class|user|host|mud)=(.+)$/s);
		if (m) out[m[1]] = m[2];
	}
	return length(out) ? out : null;
}

// MAC -> { opts, class, user, host, mud }, only what is known.
function all() {
	let out = {};
	for (let mac in fs.lsdir(DIR) ?? []) {
		if (!match(mac, /^[0-9a-f:]{17}$/s)) continue;
		let h = parse(fs.readfile(DIR + '/' + mac, 1000));
		if (h) out[mac] = h;
	}
	return out;
}

return { all, parse, KINDS };
