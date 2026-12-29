// Doorman blocked sites: sites and apps that certain devices can't open.
//
// AdGuard Home can't tell the devices apart, because their questions reach
// it through the router's own DNS (dnsmasq). So each different block list
// gets a small dnsmasq of its own, which knows nothing of the blocked names
// and passes every other question on to the router's DNS (and so through
// AdGuard Home, if it is used). nftables sends the DNS of those devices
// there, whichever server they ask.
// DNS over TLS is refused for them, and the well-known DNS over HTTPS servers
// are blocked by name, so phones fall back to the router's DNS. A VPN,
// another DNS over HTTPS server or mobile data still gets around it.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const PORT = 5391;             // the first list's port, then upwards
const MAX_LISTS = 12;
const MAX_SITES = 100;
const PREFIX = core.RUN + '/block-';
const BIN = '/usr/sbin/dnsmasq';

const APPS = {
	youtube: ['YouTube', ['youtube.com', 'youtu.be', 'yt.be', 'ytimg.com', 'googlevideo.com', 'youtube-nocookie.com',
		'youtubekids.com', 'youtubei.googleapis.com', 'youtube.googleapis.com', 'yt3.ggpht.com']],
	tiktok: ['TikTok', ['tiktok.com', 'tiktokcdn.com', 'tiktokcdn-us.com', 'tiktokcdn-eu.com', 'tiktokv.com', 'tiktokv.us', 'tiktokv.eu',
		'tiktokw.us', 'ttwstatic.com', 'ttlivecdn.com', 'byteoversea.com', 'ibytedtos.com', 'ibyteimg.com', 'muscdn.com', 'musical.ly']],
	instagram: ['Instagram', ['instagram.com', 'cdninstagram.com', 'ig.me', 'instagr.am', 'threads.net', 'threads.com']],
	games: ['Games', ['roblox.com', 'rbxcdn.com', 'rbx.com', 'epicgames.com', 'epicgames.dev', 'fortnite.com', 'unrealengine.com',
		'steampowered.com', 'steamcommunity.com', 'steamcontent.com', 'steamstatic.com', 'steamserver.net', 'minecraft.net', 'mojang.com', 'minecraftservices.com',
		'playstation.net', 'playstation.com', 'xboxlive.com', 'xbox.com', 'pubgmobile.com', 'igamecj.com', 'battlegroundsmobileindia.com',
		'garena.com', 'freefiremobile.com', 'supercell.com', 'supercell.net', 'clashofclans.com', 'clashroyaleapp.com', 'brawlstarsgame.com',
		'riotgames.com', 'leagueoflegends.com', 'playvalorant.com', 'callofduty.com', 'activision.com', 'battle.net', 'blizzard.com',
		'ea.com', 'king.com', 'hoyoverse.com', 'mihoyo.com', 'nintendo.net', 'miniclip.com', 'poki.com', 'crazygames.com']],
	video: ['Films and series', ['netflix.com', 'nflxvideo.net', 'nflxso.net', 'nflximg.net', 'nflxext.com', 'primevideo.com', 'aiv-cdn.net', 'aiv-delivery.net',
		'hotstar.com', 'hotstarext.com', 'jiohotstar.com', 'jiocinema.com', 'disneyplus.com', 'disney-plus.net', 'dssott.com', 'bamgrid.com',
		'sonyliv.com', 'zee5.com', 'mxplayer.in', 'mxplay.com', 'hulu.com', 'max.com', 'hbomax.com', 'crunchyroll.com', 'twitch.tv', 'ttvnw.net', 'jtvnw.net',
		'dailymotion.com', 'dmcdn.net', 'kick.com', 'tubitv.com', 'pluto.tv', 'paramountplus.com']],
	social: ['Social media', ['facebook.com', 'fbcdn.net', 'fb.com', 'snapchat.com', 'sc-cdn.net', 'snap-dev.net', 'reddit.com', 'redd.it', 'redditstatic.com', 'redditmedia.com',
		'twitter.com', 'x.com', 'twimg.com', 't.co', 'pinterest.com', 'pinimg.com', 'sharechat.com', 'mojapp.in', '9gag.com', 'tumblr.com']],
};

// Closed while a child does homework (family.uc). School sites, search and
// messages stay open. YouTube too when the parents say so: teachers use it.
const HOMEWORK = ['games', 'video', 'tiktok', 'instagram', 'social', 'youtube'];

// Ways around the router's DNS: Firefox asks for the first name before it
// uses its own DNS, Apple's private relay for the next two.
const AROUND = ['use-application-dns.net', 'mask.icloud.com', 'mask-h2.icloud.com', 'dns.google', 'dns.google.com', 'cloudflare-dns.com',
	'one.one.one.one', 'dns.quad9.net', 'dns.adguard-dns.com', 'dns.adguard.com', 'doh.opendns.com', 'dns.nextdns.io', 'doh.cleanbrowsing.org',
	'dns.mullvad.net', 'freedns.controld.com', 'doh.dns.sb'];

// Search engines and YouTube have an address that only gives filtered results.
const SAFE = {
	'forcesafesearch.google.com': [['216.239.38.120'], map(['com', 'co.in', 'co.uk', 'com.pk', 'com.bd', 'lk', 'com.np', 'ae', 'com.sa', 'ca', 'com.au', 'de', 'fr', 'es', 'it',
		'nl', 'pl', 'se', 'ch', 'at', 'be', 'pt', 'ru', 'com.ua', 'com.tr', 'com.br', 'com.mx', 'com.ar', 'co.id', 'com.my', 'com.sg', 'com.ph', 'co.th', 'com.vn',
		'co.jp', 'co.kr', 'com.hk', 'com.tw', 'co.za', 'com.ng', 'com.eg', 'co.ke', 'ie', 'dk', 'no', 'fi', 'cz', 'gr', 'hu', 'ro', 'co.il', 'co.nz'], (t) => 'www.google.' + t)],
	'restrict.youtube.com': [['216.239.38.120'], ['www.youtube.com', 'm.youtube.com', 'youtubei.googleapis.com', 'youtube.googleapis.com', 'www.youtube-nocookie.com']],
	'strict.bing.com': [['150.171.27.16', '150.171.28.16'], ['www.bing.com']],
};
const SAFE_FILE = core.RUN + '/safe.json';
// Cloudflare's DNS for families: it doesn't answer for adult sites and malware.
// So no list has to fit into the router's memory.
const FAMILY_DNS = ['1.1.1.3', '1.0.0.3'];

function apps() { let o = {}; for (let id, a in APPS) o[id] = a[0]; return o; }

// "https://www.Example.com/page" -> "example.com"; null when it isn't a site.
function site(x) {
	x = lc(trim('' + (x ?? '')));
	x = replace(replace(replace(x, /^[a-z]+:\/\//, ''), /[\/:?#].*$/, ''), /^www\./, '');
	x = replace(x, /\.$/, '');
	if (length(x) > 253 || !match(x, /^([a-z0-9_]([a-z0-9_-]*[a-z0-9_])?\.)+[a-z0-9-]*[a-z][a-z0-9-]*$/s)) return null;
	return x;
}

// Everything that belongs to an app from the list above, or to a site.
function domains(what) {
	if (APPS[what]) return APPS[what][1];
	let sites = require('doorman.sites'), name = sites.site_of(what);
	return sites.known(name) ? uniq([what, ...sites.domains(name)]) : [what];
}

// Today's addresses of the filtered search pages, looked up once a day; the
// ones above when that fails.
function safe_addresses() {
	let d = core.read_json(SAFE_FILE, {}), now = core.now();
	if (d.ip && now - d.time < 86400 && now >= d.time) return d.ip;
	let ip = {};
	for (let h, x in SAFE) {
		let got = [];
		for (let m in match(core.sh('nslookup -type=a ' + h + ' 127.0.0.1'), /\nAddress[^:]*: *([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)\r?(\n|$)/g) ?? []) if (m[1] != '127.0.0.1') push(got, m[1]);
		ip[h] = length(got) ? sort(uniq(got)) : d.ip?.[h] ?? x[0];
	}
	core.write_json(SAFE_FILE, { time: now, ip });
	return ip;
}

function no_dns() {
	if (!fs.stat(BIN)) return 'this router has no dnsmasq, which this needs';
	if (require('doorman.mode').behind()) return 'this router is an access point: the main router looks up the names';
	return null;
}

// Safe search and no adult sites, for a profile. Returns an error, or null.
function save_filter(c, sec, f) {
	for (let o in ['safe', 'adult']) {
		if (!(o in f)) continue;
		if (!f[o]) { c.delete('doorman', sec, o); continue; }
		let e = no_dns();
		if (e) return e;
		if (o == 'adult' && !match(core.sh('nslookup -type=a example.com ' + FAMILY_DNS[0] + ' 2>/dev/null'), /Name:/))
			return 'the filter (1.1.1.3) doesn\'t answer on your internet connection, so nothing was changed';
		c.set('doorman', sec, o, '1');
	}
	return null;
}

// Write a device's or profile's list into its section. Returns an error, or null.
function save(c, sec, b) {
	let ids = {}, sites = {};
	for (let a in b?.apps ?? []) { if (!APPS[a]) return 'unknown app: ' + a; ids[a] = true; }
	for (let s in b?.sites ?? []) {
		let n = site(s);
		if (!n) return sprintf('"%s" is not a site (like example.com)', substr('' + s, 0, 60));
		sites[n] = true;
	}
	if (length(sites) > MAX_SITES) return 'up to ' + MAX_SITES + ' sites';
	if (length(ids) || length(sites)) {
		let e = no_dns();
		if (e) return e;
	}
	for (let o, v in { block_app: ids, block_site: sites })
		if (length(v)) c.set('doorman', sec, o, sort(keys(v))); else c.delete('doorman', sec, o);
	return null;
}

// The different lists in use: [{ names, macs, port, safe, adult }]. A device
// has its own list and its profile's together, and the profile's apps whose
// time is used up for today. A profile with app limits always has one, so its
// devices use a DNS the router can count by.
function lists(devs) {
	let by = {}, profs = null, out = [], now = core.now();
	for (let d in devs) {
		let own = d.blocks ?? {}, all = {};
		let p = null;
		if (d.profile) { profs ??= require('doorman.family').profiles(core.cursor()); p = profs[d.profile]; }
		for (let b in [own, p?.blocks ?? {}]) {
			for (let a in b.apps ?? []) for (let n in APPS[a]?.[1] ?? []) all[n] = true;
			for (let n in b.sites ?? []) if (site(n) == n) all[n] = true;
		}
		// Extra time opens the used-up apps again.
		if (p && !(p.bonus_until > now) && !(d.bonus_until > now))
			for (let w in p.over.apps) for (let n in domains(w)) all[n] = true;
		if (p?.homework_until > now)
			for (let a in HOMEWORK) if (a != 'youtube' || !p.homework_youtube) for (let n in APPS[a][1]) all[n] = true;
		if (!length(all) && !p?.safe && !p?.adult && !length(p?.time?.apps ?? [])) continue;
		let key = (p?.safe ? 's' : '-') + (p?.adult ? 'a' : '-') + join(' ', sort(keys(all)));
		by[key] ??= [];
		push(by[key], d.mac);
	}
	for (let key in sort(keys(by))) {
		let safe = substr(key, 0, 1) == 's', adult = substr(key, 1, 1) == 'a', names = length(key) > 2 ? split(substr(key, 2), ' ') : [];
		// More lists than that: the rest share one with everything in it, so
		// nobody's block is dropped.
		if (length(out) >= MAX_LISTS) {
			let l = out[MAX_LISTS - 1], all = {};
			for (let n in [...l.names, ...names]) all[n] = true;
			l.names = sort(keys(all)); push(l.macs, ...by[key]);
			l.safe ||= safe; l.adult ||= adult;
			continue;
		}
		push(out, { names, macs: by[key], port: PORT + length(out), safe, adult });
	}
	return out;
}

// Safe search: these names get the filtered address, and no other answer.
function safe_lines(l) {
	let out = [], blocked = (n) => length(filter(l.names, (b) => n == b || substr(n, -length(b) - 1) == '.' + b)) > 0;
	for (let h, ips in safe_addresses()) for (let n in SAFE[h]?.[1] ?? []) {
		if (blocked(n)) continue;
		push(out, 'local=/' + n + '/');
		for (let ip in ips) push(out, 'address=/' + n + '/' + ip);
	}
	return out;
}

function config(l, lan) {
	let sites = require('doorman.sites'), c = core.cursor(), dom = null;
	c.foreach('dhcp', 'dnsmasq', (s) => { dom ??= s.domain; });
	// With the adult filter the names go there; the home's own stay here.
	let up = l.adult ? [...map(FAMILY_DNS, (s) => 'server=' + s), 'server=/' + (match(dom ?? '', /^[a-z0-9.-]+$/s) ? dom : 'lan') + '/127.0.0.1#53', 'server=/168.192.in-addr.arpa/127.0.0.1#53']
		: ['server=127.0.0.1#53'];
	return join('\n', [
		'# Doorman: blocked sites (block.uc)', 'port=' + l.port, 'interface=' + lan, 'except-interface=lo', 'bind-dynamic',
		'no-resolv', 'no-hosts', 'no-poll', ...up, 'cache-size=300', 'user=dnsmasq',
		'pid-file=' + PREFIX + l.port + '.pid',
		...(sites.wanted() ? ['log-queries=extra', 'log-facility=' + sites.LOG] : []),
		...(l.safe ? safe_lines(l) : []),
		...map([...l.names, ...AROUND], (n) => 'local=/' + n + '/'), '']);
}

function running(port) {
	let pid = trim(fs.readfile(PREFIX + port + '.pid') ?? '');
	// The process must be ours: the number may belong to another one by now.
	return match(pid, /^[0-9]+$/s) && index(fs.readfile('/proc/' + pid + '/cmdline') ?? '', PREFIX + port + '.conf') >= 0 ? pid : null;
}

function stop(port) {
	let pid = running(port);
	if (pid) { system('kill ' + pid + ' 2>/dev/null'); for (let i = 0; i < 20 && running(port); i++) sleep(50); }
	fs.unlink(PREFIX + port + '.pid');
	fs.unlink(PREFIX + port + '.conf');
}

// Start, restart and stop the small DNS servers as the lists need. Cheap when
// nothing changed, so the watcher calls it every loop too.
function apply() {
	let want = {}, lan = core.settings().lan;
	core.ensure_dir(core.RUN);
	for (let l in lists(require('doorman.devices').all())) {
		want['' + l.port] = true;
		let f = PREFIX + l.port + '.conf', txt = config(l, lan);
		if (running(l.port) && fs.readfile(f) == txt) continue;
		stop(l.port);
		fs.writefile(f, txt);
		if (system(BIN + ' -C ' + f + ' >/dev/null 2>&1') != 0) warn('blocked sites: dnsmasq did not start on port ' + l.port + '\n');
	}
	for (let p in fs.glob(PREFIX + '*.conf')) {
		let m = match(p, /block-([0-9]+)\.conf$/);
		if (m && !want[m[1]]) stop(m[1]);
	}
}

function stop_all() {
	for (let p in fs.glob(PREFIX + '*.conf')) { let m = match(p, /block-([0-9]+)\.conf$/); if (m) stop(m[1]); }
}

// The firewall's side, inside Doorman's own table (devices.apply_rules).
function rules(devs, uniq, lan) {
	let sets = '', dns = '', dot = '';
	for (let l in lists(devs)) {
		let macs = uniq(l.macs);
		if (!length(macs)) continue;
		sets += sprintf('\tset block_%d { type ether_addr; elements = { %s } }\n', l.port, join(', ', macs));
		dns += sprintf('\t\tiifname "%s" ether saddr @block_%d meta l4proto { tcp, udp } th dport 53 redirect to :%d\n', lan, l.port, l.port);
		dot += sprintf('\t\tiifname "%s" ether saddr @block_%d meta l4proto { tcp, udp } th dport 853 reject\n', lan, l.port);
	}
	if (!length(sets)) return '';
	return sets + '\tchain block_dns {\n\t\ttype nat hook prerouting priority dstnat - 8; policy accept;\n' + dns + '\t}\n' +
		'\tchain block_dot {\n\t\ttype filter hook forward priority filter - 6; policy accept;\n' + dot + '\t}\n';
}

// Changes when other devices are on the lists.
function key(devs) { return join(' ', map(lists(devs), (l) => l.port + '=' + join(',', sort(l.macs)))); }

return { apps, site, domains, no_dns, save, save_filter, HOMEWORK, key, lists, rules, apply, stop_all, tick: apply };
