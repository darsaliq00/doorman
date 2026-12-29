// Doorman DNS: who looks up the names of websites, and whether anyone on the
// way can read them.
//
//   auto        the provider's servers, or whatever was set before
//   cloudflare, google, adguard    their servers
//   encrypted   the same through HTTPS, with the package https-dns-proxy
//
// Devices keep asking the router (dnsmasq): local names, blocked sites and
// safe search work as before. Only where dnsmasq asks changes.
//
// With AdGuard Home in charge of DNS, its own upstream servers are changed
// instead; it speaks HTTPS by itself.
//
// Every change is checked with a real lookup and taken back when it fails. If
// encrypted DNS stops answering later, the watcher uses the same company's
// normal servers until it is back, so nobody is left without internet.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PACKAGE = 'https-dns-proxy', PORT = 5388;
const PREV = '/etc/doorman/dns_prev.json';              // dnsmasq before the first change
const AGH_PREV = '/etc/doorman/dns_agh_prev.json';      // AdGuard Home's upstreams before it
const STATE = core.RUN + '/dns.json';
const EVERY = 60, TRIES = 3;

const PROVIDERS = {
	cloudflare: { title: 'Cloudflare', text: 'Fast', ips: ['1.1.1.1', '1.0.0.1'], url: 'https://cloudflare-dns.com/dns-query' },
	google: { title: 'Google', text: 'Fast', ips: ['8.8.8.8', '8.8.4.4'], url: 'https://dns.google/dns-query' },
	adguard: { title: 'AdGuard', text: 'Blocks many ads and trackers', ips: ['94.140.14.14', '94.140.15.15'], url: 'https://dns.adguard-dns.com/dns-query' },
};

function as_list(v) { return v == null ? [] : type(v) == 'array' ? v : [v]; }
function agh() { return require('doorman.adguard'); }

function dnsmasq(c) {
	let sec = null;
	c.foreach('dhcp', 'dnsmasq', (s) => { sec ??= s['.name']; });
	return sec;
}

// "/name/server" sends one name elsewhere: those stay.
function rules(c, sec) { return filter(as_list(c.get('dhcp', sec, 'server')), (x) => match(x, /^\//)); }
function servers(c, sec) { return filter(as_list(c.get('dhcp', sec, 'server')), (x) => !match(x, /^\//)); }

// Which provider a list of servers belongs to.
function match_provider(list) {
	for (let id, p in PROVIDERS) {
		if (!length(list)) break;
		if (!length(filter(list, (x) => !(x in p.ips)))) return { provider: id, encrypted: false };
		if (!length(filter(list, (x) => x != p.url))) return { provider: id, encrypted: true };
	}
	return null;
}

function works(port) { return agh().lookup_works(port ?? 53); }

function restart_dnsmasq() { system('/etc/init.d/dnsmasq restart >/dev/null 2>&1'); }

function write(c, sec, list) {
	c.set('dhcp', sec, 'noresolv', '1');
	c.set('dhcp', sec, 'server', [...rules(c, sec), ...list]);
	c.commit('dhcp');
	restart_dnsmasq();
}

function put_back(c, sec, was) {
	if (was.noresolv != null) c.set('dhcp', sec, 'noresolv', was.noresolv); else c.delete('dhcp', sec, 'noresolv');
	if (length(as_list(was.server))) c.set('dhcp', sec, 'server', was.server); else c.delete('dhcp', sec, 'server');
	c.commit('dhcp');
	restart_dnsmasq();
}

// quick: without asking AdGuard Home.
function status(quick) {
	let c = core.cursor(), out = {
		via: 'router', provider: 'auto', encrypted: false, servers: [], fallback: false,
		providers: map(keys(PROVIDERS), (id) => ({ id, title: PROVIDERS[id].title, text: PROVIDERS[id].text })),
		isp: filter(as_list(require('doorman.system').wan_status().dns), (x) => match(x, /^[0-9.]+$/s)),
		installed: !!fs.stat('/usr/sbin/' + PACKAGE), package: PACKAGE,
	};
	if (require('doorman.mode').behind()) return { ...out, via: 'main' };
	if (agh().wired()) {
		out.via = 'adguard';
		if (quick) return out;
		let r = agh().call('GET', 'dns_info');
		if (r.error) return { ...out, provider: 'unknown', error: r.error, login: !!r.login };
		out.servers = as_list(r.upstream_dns);
		return { ...out, ...(match_provider(out.servers) ?? { provider: 'custom', encrypted: !!length(filter(out.servers, (x) => match(x, /^(https|tls|quic|h3):/))) }) };
	}
	let sec = dnsmasq(c);
	if (!sec) return { ...out, via: 'none' };
	out.servers = servers(c, sec);
	let p = c.get('doorman', 'dns', 'provider');
	if (PROVIDERS[p] && fs.stat(PREV)) {
		out.provider = p;
		out.encrypted = c.get('doorman', 'dns', 'encrypted') == '1';
		out.fallback = out.encrypted && !!core.read_json(STATE, {}).fallback;
	} else if (length(out.servers)) out = { ...out, ...(match_provider(out.servers) ?? { provider: 'custom' }) };
	return out;
}

// One proxy of ours only, that leaves dnsmasq and the firewall alone and
// doesn't look up its maker's test name.
function write_proxy(p) {
	fs.writefile('/etc/config/' + PACKAGE, sprintf(`config main 'config'
	option canary_domains_icloud '0'
	option canary_domains_mozilla '0'
	option dnsmasq_config_update '-'
	option force_dns '0'
	option notrack_dns '0'
	option procd_trigger_wan6 '0'
	option heartbeat_domain '-'

config https-dns-proxy
	option bootstrap_dns '%s'
	option resolver_url '%s'
	option listen_addr '127.0.0.1'
	option listen_port '%d'
	option user 'nobody'
	option group 'nogroup'
`, join(',', p.ips), p.url, PORT));
}

function start_proxy(p) {
	let conf = '/etc/config/' + PACKAGE, had = fs.stat('/usr/sbin/' + PACKAGE);
	// Somebody set it up without Doorman: not ours to change.
	if (had && core.cursor().get('doorman', 'dns', 'proxy') != '1' && system('/etc/init.d/' + PACKAGE + ' running >/dev/null 2>&1') == 0)
		return { error: 'https-dns-proxy is already running on this router with settings of its own. Change it in LuCI, or remove the package first.' };
	// Before the package comes in, so it never starts with its own settings.
	write_proxy(p);
	if (!had) {
		let r = core.pkg_install(PACKAGE);
		if (!r.ok) { fs.unlink(conf); return { error: 'the package https-dns-proxy could not be installed: ' + trim(substr(r.output, -200)) }; }
		write_proxy(p);
	}
	system(sprintf('/etc/init.d/%s enable >/dev/null 2>&1; /etc/init.d/%s restart >/dev/null 2>&1', PACKAGE, PACKAGE));
	for (let i = 0; i < 8; i++) { sleep(1000); if (works(PORT)) return null; }
	return { error: 'encrypted DNS did not answer. Your provider may block it.' };
}

function stop_proxy() { system(sprintf('/etc/init.d/%s stop >/dev/null 2>&1; /etc/init.d/%s disable >/dev/null 2>&1', PACKAGE, PACKAGE)); }

function set_adguard(id, encrypted) {
	let now = agh().call('GET', 'dns_info');
	if (now.error) return now;
	let to;
	if (id == 'auto') {
		to = core.read_json(AGH_PREV, null);
		if (!to) return { ok: true };
	} else {
		let p = PROVIDERS[id];
		to = { upstream_dns: encrypted ? [p.url] : p.ips, bootstrap_dns: p.ips };
		let t = agh().call('POST', 'test_upstream_dns', { ...to, fallback_dns: [], private_upstream: [] });
		if (t.error) return t;
		for (let s, r in t) if (s != 'ok' && r != 'OK') return { error: sprintf('%s did not answer. Nothing was changed.', p.title) };
		if (!fs.stat(AGH_PREV)) {
			core.ensure_dir('/etc/doorman');
			core.write_json(AGH_PREV, { upstream_dns: now.upstream_dns ?? [], bootstrap_dns: now.bootstrap_dns ?? [] });
		}
	}
	let r = agh().call('POST', 'dns_config', to);
	if (r.error) return r;
	sleep(500);
	if (!works()) {
		agh().call('POST', 'dns_config', { upstream_dns: now.upstream_dns ?? [], bootstrap_dns: now.bootstrap_dns ?? [] });
		return { error: 'lookups stopped working, so the change was undone' };
	}
	if (id == 'auto') fs.unlink(AGH_PREV);
	return { ok: true };
}

// f: { provider: 'auto' | cloudflare | google | adguard, encrypted }
function set(f) {
	f ??= {};
	let id = f.provider, p = PROVIDERS[id], enc = !!f.encrypted;
	if (id != 'auto' && !p) return { error: 'pick a DNS service' };
	if (require('doorman.mode').behind()) return { error: 'the main router looks up the names: change it there' };
	if (core.pending_change()) return { error: 'another change is waiting for confirmation' };
	if (agh().wired()) return set_adguard(id, enc);

	let c = core.cursor(), sec = dnsmasq(c);
	if (!sec) return { error: 'this router has no dnsmasq' };
	let was = { noresolv: c.get('dhcp', sec, 'noresolv'), server: c.get('dhcp', sec, 'server') };
	if (id == 'auto') {
		let first = core.read_json(PREV, null);
		if (!first) return { ok: true };
		put_back(c, sec, first);
	} else {
		if (enc) {
			let e = start_proxy(p);
			if (e) {
				// Back to the proxy that ran before, if one did.
				let old = PROVIDERS[c.get('doorman', 'dns', 'provider')];
				if (c.get('doorman', 'dns', 'encrypted') == '1' && old) { write_proxy(old); system('/etc/init.d/' + PACKAGE + ' restart >/dev/null 2>&1'); }
				else if (c.get('doorman', 'dns', 'proxy') == '1' || !match(e.error, /already running/)) stop_proxy();
				return e;
			}
			c.set('doorman', 'dns', 'dns');
			c.set('doorman', 'dns', 'proxy', '1');
			c.commit('doorman');
		}
		if (!fs.stat(PREV)) { core.ensure_dir('/etc/doorman'); core.write_json(PREV, was); }
		write(c, sec, enc ? ['127.0.0.1#' + PORT] : p.ips);
	}
	let ok = false;
	for (let i = 0; i < 4 && !ok; i++) { sleep(1000); ok = works(); }
	if (!ok) {
		put_back(c, sec, was);
		return { error: 'lookups did not work, so the change was undone' };
	}
	c.set('doorman', 'dns', 'dns');
	c.set('doorman', 'dns', 'provider', id);
	c.set('doorman', 'dns', 'encrypted', enc && id != 'auto' ? '1' : '0');
	c.commit('doorman');
	if (id == 'auto') fs.unlink(PREV);
	if ((!enc || id == 'auto') && c.get('doorman', 'dns', 'proxy') == '1') stop_proxy();
	fs.unlink(STATE);
	return { ok: true };
}

let last = 0;
// Watches encrypted DNS. Three misses in a row while the normal servers do
// answer: use those. Three answers in a row: back to encrypted.
function tick() {
	let now = core.now();
	if (now - last < EVERY && now >= last) return;
	last = now;
	let c = core.cursor(), p = PROVIDERS[c.get('doorman', 'dns', 'provider')];
	if (c.get('doorman', 'dns', 'encrypted') != '1' || !p || !fs.stat(PREV) || agh().wired()) return;
	let st = core.read_json(STATE, {}), good = works(PORT), sec = dnsmasq(c);
	st.good = good ? (st.good ?? 0) + 1 : 0;
	st.bad = good ? 0 : (st.bad ?? 0) + 1;
	if (!st.fallback && st.bad >= TRIES && sec) {
		if (st.bad % 5 == TRIES) system('/etc/init.d/' + PACKAGE + ' restart >/dev/null 2>&1');
		if (system(sprintf('nslookup -timeout=3 openwrt.org %s >/dev/null 2>&1', p.ips[0])) == 0) {
			write(c, sec, p.ips);
			st.fallback = true;
			core.event('dns_plain', { provider: p.title });
		}
	} else if (st.fallback && st.good >= TRIES && sec) {
		write(c, sec, ['127.0.0.1#' + PORT]);
		delete st.fallback;
		core.event('dns_encrypted', { provider: p.title });
	}
	core.ensure_dir(core.RUN);
	core.write_json(STATE, st);
}

return { status, set, tick, match_provider };
