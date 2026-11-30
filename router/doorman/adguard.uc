// Doorman ad blocking: manage AdGuard Home on the router.
//
// AdGuard Home has its own login. The app asks for it once; it is kept on
// the router only (/etc/config/doorman, section adguard), never sent back to
// the phone. Requests go to AdGuard Home's API on 127.0.0.1 with curl.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

function installed() { return !!fs.stat('/usr/bin/AdGuardHome'); }

function config_file() {
	let c = core.cursor();
	let f = c.get('adguardhome', 'config', 'config_file');
	for (let p in [f, '/etc/adguardhome/adguardhome.yaml', '/etc/adguardhome.yaml', '/opt/AdGuardHome/AdGuardHome.yaml'])
		if (p && fs.stat(p)) return p;
	return null;
}

// The web/API port from the "http:" section of AdGuard Home's settings.
function port() {
	let f = config_file();
	let in_http = false;
	for (let line in split(fs.readfile(f ?? '') ?? '', '\n')) {
		if (match(line, /^http:/)) { in_http = true; continue; }
		if (in_http && match(line, /^[^ ]/)) in_http = false;
		let m = in_http ? match(line, /^  address: .*:([0-9]+)/) : null;
		if (m) return +m[1];
		m = match(line, /^bind_port: ([0-9]+)/);
		if (m) return +m[1];
	}
	return 3000;
}

function running() { return system('pidof AdGuardHome >/dev/null 2>&1') == 0; }

function creds() {
	let c = core.cursor();
	let u = c.get('doorman', 'adguard', 'user'), p = c.get('doorman', 'adguard', 'pass');
	return length(u ?? '') ? { user: u, pass: p ?? '' } : null;
}

// One API call. Returns the decoded reply, or { error }.
function call(method, path, body, cr) {
	cr = cr ?? creds();
	if (!cr) return { error: 'connect AdGuard Home first', login: true };
	if (!fs.stat('/usr/bin/curl')) return { error: 'AdGuard Home control needs curl on the router', needs: 'curl' };
	core.ensure_dir(core.RUN);
	// Login and body go in files, not on the command line.
	let cfg = core.RUN + '/agh.curl', data = core.RUN + '/agh.body';
	fs.writefile(cfg, sprintf('user = "%s:%s"\n', replace(cr.user, /["\\]/g, ''), replace(cr.pass, /["\\]/g, '')));
	system('chmod 600 ' + cfg);
	let args = '';
	if (method == 'POST') {
		fs.writefile(data, body != null ? sprintf('%J', body) : '');
		args = sprintf("-X POST -H 'Content-Type: application/json' --data-binary @%s", data);
	}
	let out = core.sh(sprintf("curl -s -m 20 -K %s %s -w '\\n%%{http_code}' %s", cfg, args,
		core.shq(sprintf('http://127.0.0.1:%d/control/%s', port(), path))));
	fs.unlink(cfg); fs.unlink(data);
	let nl = rindex(out, '\n');
	let code = +substr(out, nl + 1), text = nl >= 0 ? substr(out, 0, nl) : out;
	if (code == 401 || code == 403) return { error: 'AdGuard Home refused the login', login: true };
	if (code == 0) return { error: 'AdGuard Home is not answering' };
	if (code >= 400) return { error: sprintf('AdGuard Home: %s', trim(text) || code) };
	return core.parse_json(text, { ok: true });
}

function summary() {
	if (!installed()) return { installed: false, package: 'adguardhome' };
	let base = { installed: true, running: running(), port: port(), connected: !!creds() };
	if (!base.running || !base.connected) return base;
	let st = call('GET', 'status');
	if (st.error) return { ...base, error: st.error, login: !!st.login };
	let stats = call('GET', 'stats');
	let flt = call('GET', 'filtering/status');
	let top = (list) => map(slice(list ?? [], 0, 8), (o) => { let k = keys(o)[0]; return { name: k, count: o[k] }; });
	return {
		...base,
		version: st.version, protection: !!st.protection_enabled,
		paused_ms: st.protection_disabled_duration ?? 0,
		queries: stats.num_dns_queries ?? 0, blocked: stats.num_blocked_filtering ?? 0,
		avg_ms: (stats.avg_processing_time ?? 0) * 1000, period: stats.time_units ?? 'hours',
		top_blocked: top(stats.top_blocked_domains), top_clients: top(stats.top_clients),
		filters: map(flt.filters ?? [], (f) => ({ id: f.id, name: f.name, url: f.url, enabled: !!f.enabled,
			rules: f.rules_count ?? 0, updated: f.last_updated ?? '' })),
		user_rules: length(flt.user_rules ?? []),
	};
}

function login(user, pass) {
	if (!installed()) return { error: 'AdGuard Home is not installed' };
	let cr = { user: trim('' + (user ?? '')), pass: '' + (pass ?? '') };
	if (!length(cr.user)) return { error: 'enter the AdGuard Home username' };
	let st = call('GET', 'status', null, cr);
	if (st.error) return st;
	let c = core.cursor();
	c.set('doorman', 'adguard', 'adguard');
	c.set('doorman', 'adguard', 'user', cr.user);
	c.set('doorman', 'adguard', 'pass', cr.pass);
	c.commit('doorman');
	return { ok: true, version: st.version };
}

// Protection on/off; minutes > 0 pauses it for that long.
function set_protection(enabled, minutes) {
	let b = { enabled: !!enabled };
	if (!enabled && minutes > 0) b.duration = int(minutes) * 60000;
	return call('POST', 'protection', b);
}

function set_filter(url, enabled) {
	let flt = call('GET', 'filtering/status');
	if (flt.error) return flt;
	for (let f in flt.filters ?? [])
		if (f.url == url)
			return call('POST', 'filtering/set_url', { url, whitelist: false, data: { name: f.name, url: f.url, enabled: !!enabled } });
	return { error: 'no such filter list' };
}

function refresh() { return call('POST', 'filtering/refresh', { whitelist: false }); }

function querylog(n) {
	let r = call('GET', sprintf('querylog?limit=%d', min(max(int(n ?? 100), 10), 300)));
	if (r.error) return r;
	return { entries: map(r.data ?? [], (q) => ({
		time: q.time, domain: q.question?.name ?? '', client: q.client_info?.name || q.client || '',
		blocked: index(q.reason ?? '', 'Filtered') == 0 && !match(q.reason ?? '', /NotFiltered/),
		reason: q.reason ?? '', rule: q.rules?.[0]?.text ?? '',
	})) };
}

// Block or allow one domain with a user rule (or remove Doorman's rule).
function rule(domain, action) {
	domain = lc(trim('' + (domain ?? '')));
	if (!match(domain, /^[a-z0-9.-]{1,253}$/)) return { error: 'bad domain' };
	let flt = call('GET', 'filtering/status');
	if (flt.error) return flt;
	let block = '||' + domain + '^', allow = '@@||' + domain + '^';
	let rules = filter(flt.user_rules ?? [], (r) => r != block && r != allow);
	if (action == 'block') push(rules, block);
	else if (action == 'allow') push(rules, allow);
	else if (action != 'remove') return { error: 'action must be block, allow or remove' };
	return call('POST', 'filtering/set_rules', { rules });
}

// For opening AdGuard Home's own page in the app, already logged in.
function web() {
	let cr = creds();
	if (!cr) return { error: 'connect AdGuard Home first', login: true };
	let p = port();
	// The tailscale firewall zone only lets in what Doorman allows.
	let c = core.cursor();
	if (c.get('firewall', 'tailscale') && c.get('firewall', 'doorman_agh', 'dest_port') != '' + p) {
		c.set('firewall', 'doorman_agh', 'rule');
		c.set('firewall', 'doorman_agh', 'name', 'Allow-AdGuard-Home-Tailscale');
		c.set('firewall', 'doorman_agh', 'src', 'tailscale');
		c.set('firewall', 'doorman_agh', 'proto', 'tcp');
		c.set('firewall', 'doorman_agh', 'dest_port', '' + p);
		c.set('firewall', 'doorman_agh', 'target', 'ACCEPT');
		c.commit('firewall');
		system('/etc/init.d/firewall reload >/dev/null 2>&1');
	}
	return { ok: true, port: p, auth: 'Basic ' + b64enc(cr.user + ':' + cr.pass) };
}

return { summary, login, set_protection, set_filter, refresh, querylog, rule, web, installed };
