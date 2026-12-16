// The web app from anywhere on the tailnet, over HTTPS: tailscale serve puts
// https://<router>.<tailnet>.ts.net/ in front of the main web server, for the
// web app and its API only (not LuCI). Browsers allow installing the web app
// as an app only over HTTPS, so this is also the address to install it from.

'use strict';

let fs = require('fs');
let core = require('doorman.core');

const BACKEND = 'http://127.0.0.1:80';
// Path on the ts.net address, path on the main web server. "/" opens the web
// app; it fetches its files from /doorman/ and the API from /cgi-bin/doorman.
const PATHS = [
	['/doorman/', '/doorman/'],
	['/cgi-bin/doorman', '/cgi-bin/doorman'],
	['/', '/doorman/'],
];

function installed() {
	return !!(fs.stat('/usr/sbin/tailscale') || fs.stat('/usr/bin/tailscale'));
}

// Which of our paths tailscale serve has, on port 443.
function served_paths(name) {
	let cfg = core.parse_json(core.sh('tailscale serve status --json 2>/dev/null'), null) ?? {};
	let out = {};
	for (let hp, web in cfg.Web ?? {}) {
		if (!match(hp, /:443$/)) continue;
		for (let path, h in web.Handlers ?? {})
			if (index(h.Proxy ?? '', BACKEND) == 0) out[path] = substr(h.Proxy, length(BACKEND));
	}
	return out;
}

function status() {
	if (!installed()) return { installed: false };
	let s = core.parse_json(core.sh('tailscale status --json 2>/dev/null'), null) ?? {};
	let state = s.BackendState ?? 'Stopped';
	let name = replace(s.Self?.DNSName ?? '', /\.$/, '');
	let out = {
		installed: true,
		running: state == 'Running',
		state: lc(state),
		name: name || null,
		magic_dns: !!s.CurrentTailnet?.MagicDNSEnabled,
		// The tailnet issues certificates only when HTTPS is turned on in its
		// admin console (DNS page); then this lists the router's name.
		https: length(s.CertDomains ?? []) > 0,
		on: false,
		url: null,
	};
	if (out.running) {
		let have = served_paths();
		out.on = have['/doorman/'] == '/doorman/' && have['/cgi-bin/doorman'] == '/cgi-bin/doorman';
		if (out.on && name) out.url = 'https://' + name + '/';
	}
	return out;
}

function set(on) {
	let st = status();
	if (!st.installed) return { error: 'Tailscale is not installed on the router' };
	if (!st.running) return { error: 'The router is not signed in to Tailscale' };
	if (on) {
		for (let p in PATHS) {
			// When serve isn't allowed on the tailnet yet, the command prints a
			// link to allow it and waits: give up after a while and pass the
			// link on.
			let out = core.sh(sprintf('timeout 25 tailscale serve --bg --yes --https=443 --set-path=%s %s 2>&1',
				core.shq(p[0]), core.shq(BACKEND + p[1])));
			if (!served_paths()[p[0]]) {
				let link = match(out, /https:\/\/login\.tailscale\.com\/\S+/);
				for (let q in PATHS) system(sprintf('tailscale serve --https=443 --set-path=%s off >/dev/null 2>&1', core.shq(q[0])));
				return link
					? { error: 'HTTPS addresses are off for this tailnet. Turn them on with the link, then try again.', enable_url: link[0] }
					: { error: 'Tailscale did not set up the address: ' + trim(out) };
			}
		}
		core.event('remote', { on: true });
	} else {
		for (let p in PATHS) system(sprintf('tailscale serve --https=443 --set-path=%s off >/dev/null 2>&1', core.shq(p[0])));
		core.event('remote', { on: false });
	}
	return status();
}

return { status, set };
