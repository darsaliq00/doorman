// Doorman device pages: the web page of a printer, camera or storage box at
// home, opened in the app from anywhere.
//
// The app reaches this router over Tailscale. For one page of one device the
// router then opens a port, only on Tailscale and only for the phone that
// asked, and passes it on. The rules live in the running firewall alone:
// nothing is written to its settings, and they are gone when the page closes,
// after half an hour, or with a restart. Never open to the internet.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const FILE = core.RUN + '/pages.json';
const FIRST = 8121, LAST = 8130, KEEP = 1800;
// Where devices usually have a page.
const WEB = [80, 443, 8080, 8443, 81, 88, 631, 3000, 5000, 5001, 8000, 8006, 8081, 8088, 8096, 8123, 9000, 9090, 10000, 32400];
const TLS = [443, 5001, 8006, 8443];

function private_ip(ip) { return !!match(ip ?? '', /^(10|192\.168|172\.(1[6-9]|2[0-9]|3[01]))\.[0-9.]+$/s); }
function tailnet(ip) {
	let m = match(ip ?? '', /^100\.([0-9]{1,3})\.[0-9]{1,3}\.[0-9]{1,3}$/s);
	return !!m && +m[1] >= 64 && +m[1] <= 127;
}

function device(mac) {
	mac = lc('' + (mac ?? ''));
	for (let d in require('doorman.devices').list()) if (d.mac == mac) return d;
	return null;
}

// The title of a page, as plain text.
function title(html) {
	let m = match(html ?? '', /<title[^>]*>([^<]{1,200})/is);
	if (!m) return null;
	let t = m[1];
	for (let k, v in { '&amp;': '&', '&quot;': '"', '&#39;': "'", '&nbsp;': ' ', '&lt;': '<', '&gt;': '>' }) t = replace(t, k, v);
	t = trim(replace(t, /[[:space:][:cntrl:]]+/gs, ' '));
	return length(t) ? substr(t, 0, 80) : null;
}

// Which pages a device has.
function look(mac) {
	let d = device(mac);
	if (!d) return { error: 'unknown device' };
	if (!d.online || !private_ip(d.ip)) return { error: 'this device is not online' };
	let open = require('doorman.ports').probe([d.ip], WEB)[d.ip] ?? [], urls = {};
	for (let p in open) if (!(+p in TLS)) urls[p] = sprintf('http://%s:%s/', d.ip, p);
	let got = core.fetch_all(urls, 4);
	return { ok: true, ip: d.ip, pages: map(open, (p) => ({ port: +p, https: +p in TLS, title: title(got[p]) })) };
}

function load() { return core.read_json(FILE, []) ?? []; }

// Make the running firewall match the list.
function sync(list) {
	let txt = 'table ip doorman_page { }\ndelete table ip doorman_page\n';
	for (let line in split(core.sh('nft -a list chain inet fw4 forward 2>/dev/null'), '\n')) {
		let m = match(line, /comment "doorman_page".* handle ([0-9]+)/s);
		if (m) txt += sprintf('delete rule inet fw4 forward handle %s\n', m[1]);
	}
	if (length(list)) {
		let pre = '', post = '';
		for (let p in list) {
			pre += sprintf('\t\tiifname "%s" ip saddr %s tcp dport %d dnat to %s:%d\n', p.dev, p.from, p.port, p.ip, p.to);
			post += sprintf('\t\tip saddr %s ip daddr %s tcp dport %d ct status dnat masquerade\n', p.from, p.ip, p.to);
			txt += sprintf('insert rule inet fw4 forward iifname "%s" ip saddr %s ip daddr %s tcp dport %d ct status dnat accept comment "doorman_page"\n', p.dev, p.from, p.ip, p.to);
		}
		txt += 'table ip doorman_page {\n\tchain pre {\n\t\ttype nat hook prerouting priority -110; policy accept;\n' + pre +
			'\t}\n\tchain post {\n\t\ttype nat hook postrouting priority 90; policy accept;\n' + post + '\t}\n}\n';
	}
	core.ensure_dir(core.RUN);
	let f = core.RUN + '/pages.nft';
	fs.writefile(f, txt);
	let bad = trim(core.sh('nft -f ' + f + ' 2>&1'));
	fs.unlink(f);
	return bad;
}

function save(list) { core.ensure_dir(core.RUN); core.write_json(FILE, list); }

// End what still runs through a page that was closed.
function cut(p) { system(sprintf('conntrack -D -p tcp -s %s --orig-port-dst %d >/dev/null 2>&1', p.from, p.port)); }

// from: the address of the phone that asks.
function open(mac, port, from) {
	from = replace('' + (from ?? ''), /^::ffff:/, '');
	if (!tailnet(from)) return { error: 'only a phone on Tailscale needs this' };
	if (!match('' + (port ?? ''), /^[0-9]{1,5}$/s) || +port < 1 || +port > 65535) return { error: 'the port must be 1 to 65535' };
	let d = device(mac);
	if (!d) return { error: 'unknown device' };
	if (!d.online || !private_ip(d.ip)) return { error: 'this device is not online' };
	if (!fs.stat('/sbin/fw4')) return { error: 'this needs OpenWrt 22.03 or newer' };
	let way = core.sh('ip -4 route get ' + d.ip + ' 2>/dev/null');
	if (match(way, /^local /) || index(way, ' via ') >= 0) return { error: 'this device is not in this router\'s home network' };
	let back = match(core.sh('ip -4 route get ' + from + ' 2>/dev/null'), / dev ([A-Za-z0-9_.-]+)/);
	if (!back) return { error: 'the way back to this phone is missing' };

	let list = filter(load(), (p) => p.until > core.now()), mine = null, used = {};
	for (let p in list) { used[p.port] = true; if (p.from == from && p.ip == d.ip && p.to == +port) mine = p; }
	if (!mine) {
		let busy = core.sh('netstat -ltn');
		for (let p = FIRST; p <= LAST && !mine; p++)
			if (!used[p] && index(busy, ':' + p + ' ') < 0) mine = { port: p, from, dev: back[1], ip: d.ip, to: +port, mac: d.mac };
		if (!mine) return { error: 'too many pages are open already. Close one first' };
		push(list, mine);
	}
	mine.until = core.now() + KEEP;
	let bad = sync(list);
	if (length(bad)) { sync([]); save([]); return { error: 'the firewall refused it: ' + substr(bad, 0, 200) }; }
	save(list);
	return { ok: true, port: mine.port, minutes: KEEP / 60, name: d.name || d.hostname || d.mac };
}

function close(port, from) {
	from = replace('' + (from ?? ''), /^::ffff:/, '');
	let list = load(), left = filter(list, (p) => !(p.port == +port && p.from == from));
	if (length(left) == length(list)) return { ok: true };
	sync(left); save(left);
	for (let p in list) if (!(p in left)) cut(p);
	return { ok: true };
}

// Called by the watcher: ends old ones, and puts the rules back when the
// firewall was loaded again.
function tick() {
	let list = load();
	if (!length(list)) return;
	let now = core.now(), left = filter(list, (p) => p.until > now && p.until <= now + KEEP + 60);
	if (length(left) == length(list) && index(core.sh('nft list chain inet fw4 forward 2>/dev/null'), '"doorman_page"') >= 0) return;
	sync(left); save(left);
	for (let p in list) if (!(p in left)) cut(p);
}

return { look, open, close, tick, title, sync };
