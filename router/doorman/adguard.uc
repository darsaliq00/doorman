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

// AdGuard Home's DNS port, from the "dns:" section (null before its setup).
function dns_port() {
	let f = config_file();
	if (!f) return null;
	let in_dns = false;
	for (let line in split(fs.readfile(f) ?? '', '
')) {
		if (match(line, /^dns:/)) { in_dns = true; continue; }
		if (in_dns && match(line, /^[^ ]/)) in_dns = false;
		let m = in_dns ? match(line, /^  port: ([0-9]+)/) : null;
		if (m) return +m[1];
	}
	return null;
}

// Does the router's own DNS (dnsmasq) go through AdGuard Home?
function wired() {
	let p = dns_port();
	if (!p) return false;
	if (p == 53) return true;
	let c = core.cursor(), ok = false;
	c.foreach('dhcp', 'dnsmasq', (s) => {
		for (let srv in (type(s.server) == 'array' ? s.server : [s.server]))
			if (srv == '127.0.0.1#' + p) ok = true;
	});
	return ok;
}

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
	let base = { installed: true, running: running(), port: port(), connected: !!creds(),
		needs_setup: !config_file(), dns_port: dns_port(), wired: wired() };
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

// Today in numbers (or the last 24 hours, when AdGuard Home counts by the hour).
function day() {
	let r = { installed: installed(), running: running(), connected: !!creds() };
	if (!r.installed || !r.running || !r.connected) return r;
	let st = call('GET', 'status');
	if (st.error) return { ...r, error: st.error };
	let s = call('GET', 'stats'), hours = (s.time_units ?? 'hours') == 'hours';
	let sum = (l) => { let n = 0; for (let x in slice(l ?? [], hours ? -24 : -1)) n += x; return n; };
	return { ...r, protection: !!st.protection_enabled, paused_ms: st.protection_disabled_duration ?? 0,
		today: !hours, counted: !s.error, queries: sum(s.dns_queries), blocked: sum(s.blocked_filtering) };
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

// --- First-time setup: AdGuard Home's own setup page, done for the user.

const PREV = '/etc/doorman/agh_dnsmasq_prev.json';

function port_free(p) {
	return system(sprintf("netstat -lnu 2>/dev/null | grep -q ':%d '", p)) != 0;
}

function lookup_works(dport) {
	return system(sprintf('nslookup -port=%d -timeout=3 openwrt.org 127.0.0.1 >/dev/null 2>&1', dport)) == 0;
}

// Undo wire(): put dnsmasq back to how it was.
function unwire() {
	let prev = core.read_json(PREV, null);
	if (!prev) return { ok: true };
	let c = core.cursor();
	if (prev.noresolv != null) c.set('dhcp', prev.sec, 'noresolv', prev.noresolv); else c.delete('dhcp', prev.sec, 'noresolv');
	if (prev.server != null) c.set('dhcp', prev.sec, 'server', prev.server); else c.delete('dhcp', prev.sec, 'server');
	c.commit('dhcp');
	fs.unlink(PREV);
	system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
	return { ok: true };
}

// Send the router's DNS through AdGuard Home: dnsmasq keeps port 53, DHCP and
// local names, and forwards everything else to AdGuard Home on 127.0.0.1.
function wire() {
	let p = dns_port();
	if (!p) return { error: 'finish AdGuard Home setup first' };
	if (p == 53) return { ok: true };
	if (!lookup_works(p)) return { error: sprintf('AdGuard Home is not answering DNS on port %d', p) };
	let c = core.cursor();
	let sec = null;
	c.foreach('dhcp', 'dnsmasq', (s) => { sec = sec ?? s['.name']; });
	if (!sec) return { error: 'no dnsmasq settings found' };
	if (!fs.stat(PREV)) {
		core.ensure_dir('/etc/doorman');
		core.write_json(PREV, { sec, noresolv: c.get('dhcp', sec, 'noresolv'), server: c.get('dhcp', sec, 'server') });
	}
	c.set('dhcp', sec, 'noresolv', '1');
	c.set('dhcp', sec, 'server', ['127.0.0.1#' + p]);
	c.commit('dhcp');
	system('/etc/init.d/dnsmasq restart >/dev/null 2>&1');
	sleep(1500);
	if (!lookup_works(53)) { unwire(); return { error: 'DNS stopped working through AdGuard Home, so the change was undone' }; }
	return { ok: true };
}

// One tap: answers AdGuard Home's first-run setup (login, ports) and points
// the router's DNS at it. On an already set-up AdGuard Home it checks the
// login and only does the DNS part.
function setup(user, pass) {
	if (!installed()) return { error: 'AdGuard Home is not installed' };
	user = trim('' + (user ?? '')); pass = '' + (pass ?? '');
	if (!length(user)) return { error: 'choose a username' };
	if (!config_file()) {
		if (length(pass) < 8) return { error: 'the password needs at least 8 characters' };
		if (!fs.stat('/usr/bin/curl')) return { error: 'AdGuard Home setup needs curl on the router', needs: 'curl' };
		system('/etc/init.d/adguardhome enable; /etc/init.d/adguardhome restart >/dev/null 2>&1');
		// Its setup page listens on port 3000 until the setup is done.
		let up = false;
		for (let i = 0; i < 20 && !up; i++) {
			up = core.sh("curl -s -m 2 -o /dev/null -w '%{http_code}' http://127.0.0.1:3000/control/install/get_addresses") == '200';
			if (!up) sleep(1000);
		}
		if (!up) return { error: 'AdGuard Home setup page did not start' };
		let dp = port_free(5353) ? 5353 : 5354;
		core.ensure_dir(core.RUN);
		let data = core.RUN + '/agh.body';
		fs.writefile(data, sprintf('%J', { web: { ip: '0.0.0.0', port: 3000 }, dns: { ip: '127.0.0.1', port: dp },
			username: user, password: pass }));
		let out = core.sh(sprintf("curl -s -m 30 -X POST -H 'Content-Type: application/json' --data-binary @%s -w '\n%%{http_code}' http://127.0.0.1:3000/control/install/configure", data));
		fs.unlink(data);
		let nl = rindex(out, '
');
		if (substr(out, nl + 1) != '200') return { error: 'AdGuard Home setup failed: ' + trim(nl >= 0 ? substr(out, 0, nl) : out) };
		for (let i = 0; i < 15 && !dns_port(); i++) sleep(1000);
		sleep(2000);
	}
	let r = login(user, pass);
	if (r.error) return r;
	let w = wire();
	if (w.error) return { ...w, logged_in: true };
	return { ok: true, version: r.version, dns_port: dns_port() };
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

// Whole sites that a user rule blocks or allows: { blocked, allowed }.
function rules_of() {
	let flt = call('GET', 'filtering/status'), out = { blocked: [], allowed: [] };
	if (flt.error) return { ...out, error: flt.error };
	for (let r in flt.user_rules ?? []) {
		let m = match(r, /^(@@)?\|\|([a-z0-9._-]+)\^$/s);
		if (m) push(m[1] ? out.allowed : out.blocked, m[2]);
	}
	return out;
}

// Can it block a site for everyone?
function ready() { return installed() && running() && !!creds() && wired(); }

// Block or allow one domain with a user rule (or remove Doorman's rule).
function rule(domain, action) {
	domain = lc(trim('' + (domain ?? '')));
	if (!match(domain, /^[a-z0-9.-]{1,253}$/s)) return { error: 'bad domain' };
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
	let c = core.cursor(), zone = core.ts_zone(c);
	if (zone && (c.get('firewall', 'doorman_agh', 'dest_port') != '' + p || c.get('firewall', 'doorman_agh', 'src') != zone)) {
		c.set('firewall', 'doorman_agh', 'rule');
		c.set('firewall', 'doorman_agh', 'name', 'Allow-AdGuard-Home-Tailscale');
		c.set('firewall', 'doorman_agh', 'src', zone);
		c.set('firewall', 'doorman_agh', 'proto', 'tcp');
		c.set('firewall', 'doorman_agh', 'dest_port', '' + p);
		c.set('firewall', 'doorman_agh', 'target', 'ACCEPT');
		c.commit('firewall');
		system('/etc/init.d/firewall reload >/dev/null 2>&1');
	}
	return { ok: true, port: p, auth: 'Basic ' + b64enc(cr.user + ':' + cr.pass) };
}

return { running, wired, ready, day, rules_of, call, lookup_works, summary, login, setup, wire, unwire, set_protection, set_filter, refresh, querylog, rule, web, installed };
