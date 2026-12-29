// Doorman dynamic DNS: keeps a name like myhome.duckdns.org pointing at the
// router's internet address, which changes now and then.
//
// It only makes sense when that address can be reached from the internet.
// Behind a provider's shared address (CGNAT) or another router it can't, so
// that is checked first.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const STATE = '/etc/doorman/ddns.json';
const RETRY = 600;
const REFRESH = 25 * 86400;      // some services drop names that aren't renewed for a month

// {host} {token} {user} {pass} {ip} are filled in. ok: what the answer
// starts with; stop: answers that won't get better by asking again.
const PROVIDERS = {
	duckdns: { title: 'DuckDNS', needs: ['host', 'token'],
		url: 'https://www.duckdns.org/update?domains={host}&token={token}&ip={ip}', ok: /^OK/, stop: /^KO/ },
	noip: { title: 'No-IP', needs: ['host', 'user', 'pass'], login: true,
		url: 'https://dynupdate.no-ip.com/nic/update?hostname={host}&myip={ip}', ok: /^(good|nochg)/, stop: /^(nohost|badauth|badagent|!donator|abuse)/ },
	dynu: { title: 'Dynu', needs: ['host', 'user', 'pass'], login: true,
		url: 'https://api.dynu.com/nic/update?hostname={host}&myip={ip}', ok: /^(good|nochg)/, stop: /^(nohost|badauth|notfqdn|abuse|!donator)/ },
	custom: { title: 'Another service (its update link)', needs: ['host', 'url'], ok: /^/, stop: null },
};

function enc(s) { return replace('' + s, /[^A-Za-z0-9._~-]/g, (ch) => sprintf('%%%02X', ord(ch))); }

// Addresses nobody can reach from the internet: private ones (another router
// in between) and the range providers use for shared addresses.
function shared(ip) {
	let p = map(split(ip ?? '', '.'), (x) => +x);
	if (length(p) != 4) return null;
	if (p[0] == 100 && p[1] >= 64 && p[1] <= 127) return 'cgnat';
	if (p[0] == 10 || (p[0] == 172 && p[1] >= 16 && p[1] <= 31) || (p[0] == 192 && p[1] == 168)) return 'private';
	return null;
}

function conf(c) {
	let g = (o) => c.get('doorman', 'ddns', o) ?? '';
	return { on: g('on') == '1', provider: g('provider'), host: g('host'), user: g('user'), token: g('token'), pass: g('password'), url: g('secret_url') };
}

function status() {
	let c = core.cursor(), f = conf(c), st = core.read_json(STATE, {});
	let ip = require('doorman.system').wan_status().ip ?? '';
	return {
		on: f.on, provider: f.provider, host: f.host, user: f.user, has_secret: !!(length(f.token) || length(f.pass) || length(f.url)),
		wan_ip: ip, shared: shared(ip), ip: st.ip ?? '', time: st.time ?? 0, error: f.on ? (st.error ?? null) : null,
		providers: map(keys(PROVIDERS), (id) => ({ id, title: PROVIDERS[id].title, needs: PROVIDERS[id].needs })),
	};
}

// One update. The link and login go in a file, not on the command line.
function send(f, ip) {
	let p = PROVIDERS[f.provider];
	let url = f.provider == 'custom' ? replace(replace(f.url, /\{ip\}/g, ip), /\{host\}/g, enc(f.host)) : p.url;
	if (f.provider != 'custom')
		for (let k, v in { host: f.host, token: f.token, ip }) url = replace(url, '{' + k + '}', enc(v));
	let out, rc;
	if (fs.stat('/usr/bin/curl')) {
		let q = (s) => replace(replace('' + s, /\\/g, '\\\\'), /"/g, '\\"'), file = core.RUN + '/ddns.curl';
		core.ensure_dir(core.RUN);
		fs.writefile(file, '');
		system('chmod 600 ' + file);
		fs.writefile(file, sprintf('url = "%s"\n%s', q(url), p.login ? sprintf('user = "%s:%s"\n', q(f.user), q(f.pass)) : ''));
		out = core.sh('curl -s -f -m 20 -A "Doorman-Router/1.0" -K ' + file + ' 2>/dev/null; echo "rc=$?"');
		fs.unlink(file);
	} else
		out = core.sh(sprintf('uclient-fetch -q -T 20 -U "Doorman-Router/1.0" %s -O - %s 2>/dev/null; echo "rc=$?"',
			p.login ? sprintf('--user=%s --password=%s', core.shq(f.user), core.shq(f.pass)) : '', core.shq(url)));
	let m = match(out, /rc=([0-9]+)\s*$/);
	rc = m ? +m[1] : 1;
	let text = trim(replace(out, /rc=[0-9]+\s*$/, ''));
	if (rc == 0 && match(text, p.ok)) return { ok: true };
	if (p.stop && match(text, p.stop)) return { error: p.title + ' refused it: check the name and the login', stop: true };
	return { error: length(text) && rc == 0 ? sprintf('%s answered: %s', p.title, substr(replace(text, /[[:cntrl:]]+/g, ' '), 0, 80)) : p.title + ' could not be reached, or refused it' };
}

function update(f, ip) {
	let st = core.read_json(STATE, {}), r = send(f, ip);
	st.tried = core.now();
	st.error = r.error ?? null;
	st.stop = !!r.stop;
	st.tried_ip = ip;
	if (r.ok) {
		if (st.ip && st.ip != ip) core.event('ddns', { host: f.host, ip });
		st.ip = ip; st.time = st.tried;
	}
	core.ensure_dir('/etc/doorman');
	core.write_json(STATE, st);
	return r;
}

// f: { on, provider, host, user, token, pass, url }. Empty secrets keep the old ones.
function set(f) {
	f ??= {};
	let c = core.cursor(), old = conf(c);
	if (!f.on) {
		if (c.get('doorman', 'ddns')) c.set('doorman', 'ddns', 'on', '0');
		c.commit('doorman');
		return { ok: true };
	}
	let ip = require('doorman.system').wan_status().ip ?? '', why = shared(ip);
	if (why == 'cgnat') return { error: 'your provider shares one internet address between many homes, so a name can\'t lead to yours. Ask the provider for a public address, or use Tailscale' };
	if (why == 'private') return { error: 'another router or modem is between this one and the internet, so a name can\'t lead here. Set the dynamic DNS up there, or put it in bridge mode' };
	if (!length(ip)) return { error: 'the router has no internet address now' };
	let p = PROVIDERS[f.provider ?? ''];
	if (!p) return { error: 'pick a service' };
	let n = { provider: f.provider, on: true }, same = old.provider == f.provider;
	for (let k in ['host', 'user', 'token', 'pass', 'url']) {
		n[k] = trim('' + (f[k] ?? ''));
		if (!length(n[k]) && same && k != 'host') n[k] = old[k];
		if (length(n[k]) > 500 || match(n[k], /[[:cntrl:]]/)) return { error: 'that text is too long or has odd characters' };
		if (k in p.needs && !length(n[k])) return { error: { host: 'enter the name', user: 'enter the user name', token: 'enter the token', pass: 'enter the password', url: 'enter the update link' }[k] };
	}
	if (f.provider == 'duckdns') n.host = replace(lc(n.host), /\.duckdns\.org$/, '');
	if (!match(n.host, /^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$/s)) return { error: 'the name has odd characters' };
	if (f.provider == 'custom' && !match(n.url, /^https?:\/\/[^[:cntrl:] "\\]+$/s)) return { error: 'the update link must start with https://' };
	// Try it before saving it.
	fs.unlink(STATE);
	let r = update(n, ip);
	if (r.error) { fs.unlink(STATE); return { error: r.error }; }
	c.set('doorman', 'ddns', 'ddns');
	for (let k, v in { on: '1', provider: n.provider, host: n.host, user: n.user, token: n.token, password: n.pass, secret_url: n.url })
		if (length(v)) c.set('doorman', 'ddns', k, v); else c.delete('doorman', 'ddns', k);
	c.commit('doorman');
	return { ok: true, ip };
}

// Called by the watcher every loop.
let next = 0;
function tick() {
	let now = core.now();
	if (now < next && next - now < 3600) return;
	next = now + 60;
	let f = conf(core.cursor());
	if (!f.on || !PROVIDERS[f.provider]) return;
	let ip = require('doorman.system').wan_status().ip ?? '';
	if (!length(ip) || shared(ip)) return;
	let st = core.read_json(STATE, {});
	if (st.stop && st.tried_ip == ip) return;
	if (st.error ? now - (st.tried ?? 0) < RETRY : st.ip == ip && now - (st.time ?? 0) < REFRESH) return;
	update(f, ip);
}

return { status, set, tick, shared };
