// The WiFi walk test: how well a phone is connected in every room. The app
// asks here for a code (signed in as always) and then talks to the router
// straight over the WiFi with nothing but that code, so its key never travels
// where the phone may be in somebody else's network.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/walk.json';
const TIME = 3600, MOST = 60;           // a code works for an hour; megabytes in one go

function begin() {
	let st = core.read_json(FILE, null), now = core.mono(), ip = core.cursor().get('network', 'lan', 'ipaddr');
	if (type(ip) == 'array') ip = ip[0];
	ip = split(ip ?? '', '/')[0];
	if (!length(ip)) ip = split(trim(core.sh("ip -4 -o addr show dev " + core.shq(core.settings().lan) + " | awk '{print $4}' | head -1")), '/')[0];
	if (!st || st.until < now + 600) st = { code: trim(core.sh("head -c 16 /dev/urandom | hexdump -v -e '1/1 \"%02x\"'")), until: now + TIME };
	core.ensure_dir(core.RUN);
	core.write_json(FILE, st);
	fs.chmod(FILE, 0600);
	return { ip, code: st.code, port: 8099 };
}

function good(code) {
	let st = core.read_json(FILE, null);
	return type(code) == 'string' && length(code) == 32 && st?.code == code && st.until > core.mono();
}

function mac_of(ip) {
	ip = replace(ip ?? '', /^::ffff:/, '');
	if (!match(ip, /^[0-9a-f.:]+$/s)) return null;
	return match(core.sh('ip neigh show ' + core.shq(ip) + ' 2>/dev/null'), /lladdr ([0-9a-f:]{17})/)?.[1] ?? null;
}

// How the router hears whoever asks: null when another access point does.
function heard(ip) {
	let mac = mac_of(ip);
	if (!mac) return null;
	let c = filter(require('doorman.wifidoc').clients().clients, (x) => x.mac == mac)[0];
	return c ? { ssid: c.ssid, band: c.band, channel: c.channel, signal: c.signal, link: c.tx_mbps ?? null, rating: c.rating } : null;
}

return { begin, good, heard, mac_of, MOST };
