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
};

// Ways around the router's DNS: Firefox asks for the first name before it
// uses its own DNS, Apple's private relay for the next two.
const AROUND = ['use-application-dns.net', 'mask.icloud.com', 'mask-h2.icloud.com', 'dns.google', 'dns.google.com', 'cloudflare-dns.com',
	'one.one.one.one', 'dns.quad9.net', 'dns.adguard-dns.com', 'dns.adguard.com', 'doh.opendns.com', 'dns.nextdns.io', 'doh.cleanbrowsing.org',
	'dns.mullvad.net', 'freedns.controld.com', 'doh.dns.sb'];

function apps() { let o = {}; for (let id, a in APPS) o[id] = a[0]; return o; }

// "https://www.Example.com/page" -> "example.com"; null when it isn't a site.
function site(x) {
	x = lc(trim('' + (x ?? '')));
	x = replace(replace(replace(x, /^[a-z]+:\/\//, ''), /[\/:?#].*$/, ''), /^www\./, '');
	x = replace(x, /\.$/, '');
	if (length(x) > 253 || !match(x, /^([a-z0-9_]([a-z0-9_-]*[a-z0-9_])?\.)+[a-z0-9-]*[a-z][a-z0-9-]*$/)) return null;
	return x;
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
		if (!fs.stat(BIN)) return 'this router has no dnsmasq, which this needs';
		if (require('doorman.mode').status().mode == 'ap') return 'this router is an access point: the main router looks up the names';
	}
	for (let o, v in { block_app: ids, block_site: sites })
		if (length(v)) c.set('doorman', sec, o, sort(keys(v))); else c.delete('doorman', sec, o);
	return null;
}

// The different lists in use: [{ names, macs, port }]. A device has its own
// list and its profile's together.
function lists(devs) {
	let by = {}, profs = null, out = [];
	for (let d in devs) {
		let own = d.blocks ?? {}, all = {};
		let prof = null;
		if (d.profile) { profs ??= require('doorman.family').profiles(core.cursor()); prof = profs[d.profile]?.blocks; }
		for (let b in [own, prof ?? {}]) {
			for (let a in b.apps ?? []) for (let n in APPS[a]?.[1] ?? []) all[n] = true;
			for (let n in b.sites ?? []) if (site(n) == n) all[n] = true;
		}
		if (!length(all)) continue;
		let key = join(' ', sort(keys(all)));
		by[key] ??= [];
		push(by[key], d.mac);
	}
	for (let key in sort(keys(by))) {
		// More lists than that: the rest share one with everything in it, so
		// nobody's block is dropped.
		if (length(out) >= MAX_LISTS) {
			let l = out[MAX_LISTS - 1], all = {};
			for (let n in [...l.names, ...split(key, ' ')]) all[n] = true;
			l.names = sort(keys(all)); push(l.macs, ...by[key]);
			continue;
		}
		push(out, { names: split(key, ' '), macs: by[key], port: PORT + length(out) });
	}
	return out;
}

function config(l, lan) {
	return join('\n', [
		'# Doorman: blocked sites (block.uc)', 'port=' + l.port, 'interface=' + lan, 'except-interface=lo', 'bind-dynamic',
		'no-resolv', 'no-hosts', 'no-poll', 'server=127.0.0.1#53', 'cache-size=300', 'user=dnsmasq',
		'pid-file=' + PREFIX + l.port + '.pid',
		...map([...l.names, ...AROUND], (n) => 'local=/' + n + '/'), '']);
}

function running(port) {
	let pid = trim(fs.readfile(PREFIX + port + '.pid') ?? '');
	// The process must be ours: the number may belong to another one by now.
	return match(pid, /^[0-9]+$/) && index(fs.readfile('/proc/' + pid + '/cmdline') ?? '', PREFIX + port + '.conf') >= 0 ? pid : null;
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

return { apps, site, save, lists, rules, apply, stop_all, tick: apply };
