// Doorman packages: a "store" for OpenWrt packages (apk on 25.x and newer,
// opkg on 23.05/24.10). Search the catalogue, see details, install, remove
// and update one package at a time.
//
// Installs and removals run in the background (they can take longer than a
// web request may last); the app polls job(). Core packages can't be removed
// from the app, and installs are refused when they won't fit in flash.
'use strict';

let fs = require('fs');
let core = require('doorman.core');

const CAT = core.RUN + '/pkgcat.tsv';      // name \t version \t size \t description
const JOB = core.RUN + '/pkgjob.json';
const JOBLOG = core.RUN + '/pkgjob.log';
const CAT_MAX_AGE = 6 * 3600;

function apk() { return !!fs.stat('/usr/bin/apk'); }

// Removing these from the app could cut the router off or break Doorman.
const PROTECTED_SRC = '^(base-files|busybox|kernel|kmod-.*|libc|libgcc.*|libpthread|librt|firewall4|nftables.*|' +
	'dropbear|openssh-server|uhttpd.*|ucode.*|rpcd.*|ubus|ubusd|ubox|procd.*|netifd|dnsmasq.*|odhcp.*|tailscale|doorman|' +
	'apk.*|opkg|uci|fstools|fwtool|mtd|logd|wpad.*|hostapd.*|iw|iwinfo|wireless-regdb|jsonfilter|urandom-seed|urngd|' +
	'ppp|ppp-mod-.*|mt76.*|luci-base|libubox.*|libuci.*|libnl.*|zlib|libopenssl.*|libmbedtls.*|libustream.*|ca-bundle|' +
	'ca-certificates|uclient-fetch|libjson-c.*|libblobmsg.*|libiwinfo.*|libnftnl.*|libmnl.*)$';
const PROTECTED = regexp(PROTECTED_SRC);

function is_protected(name) { return !!match(name, PROTECTED); }

function good_name(n) { return match('' + (n ?? ''), /^[a-zA-Z0-9][a-zA-Z0-9._+-]{0,80}$/s); }

// --- Categories, like an app store's ---
//
// From the package's source section in OpenWrt (its "origin", e.g.
// feeds/packages/utils/nano) plus keywords for the groups people look for.
// Translations and libraries get hidden categories: they're pulled in
// automatically and would only clutter the store.

const CATEGORIES = [
	// id, title, icon
	['vpn',       'VPN',                         '🔐'],
	['privacy',   'Ad blocking & privacy',       '🛡️'],
	['speed',     'Speed & gaming',              '🎮'],
	['tools',     'Network tools',               '🧰'],
	['monitor',   'Monitoring & stats',          '📊'],
	['storage',   'Storage & sharing',           '💾'],
	['smarthome', 'Smart home & IoT',            '🏠'],
	['shell',     'Editors & shell',             '⌨️'],
	['web',       'Web, mail & servers',         '🌐'],
	['luciapps',  'Router web apps (LuCI)',      '🧩'],
	['themes',    'Themes',                      '🎨'],
	['network',   'Networking',                  '📡'],
	['utilities', 'Utilities',                   '🔧'],
	['media',     'Media & sound',               '🎵'],
	['dev',       'Programming & languages',     '💻'],
	['drivers',   'Drivers & kernel modules',    '⚙️'],
	['other',     'Other',                       '📦'],
];
const HIDDEN = ['i18n', 'libs'];

const KEYWORDS = [
	['vpn',       /wireguard|openvpn|tailscale|zerotier|netbird|strongswan|ipsec|softether|vpnc|openconnect|xl2tpd|pptp|nebula/],
	['privacy',   /adguard|adblock|banip|https-dns-proxy|dnscrypt|stubby|unbound|^tor$|^tor-|privoxy|dnsproxy|blocklist/],
	['speed',     /sqm|qos|^cake|irqbalance|upnp|nft-qos|smartdns|autorate/],
	['monitor',   /nlbwmon|vnstat|collectd|statistics|bandwidth|prometheus|netdata|snmp|zabbix|bmon|iftop|nethogs/],
	['storage',   /samba|ksmbd|^nfs|usb-storage|block-mount|minidlna|transmission|aria2|vsftpd|dlna|e2fsprogs|ntfs|exfat|hd-idle/],
	['smarthome', /mosquitto|mqtt|zigbee|homeassistant|domoticz|node-red|tasmota|^bluez/],
	['tools',     /tcpdump|iperf|^mtr|nmap|^curl$|^wget|bind-dig|ethtool|arp-scan|speedtest|traceroute|socat|netcat|ncat|whois|knot-dig|^drill/],
	['shell',     /^nano|^vim|^htop|^btop|^tmux|^screen$|^bash$|^zsh$|^fish$|^mc$|^less$|^tree$|^jq$|coreutils|findutils/],
	['web',       /nginx|lighttpd|^php|caddy|haproxy|squid|uwsgi|apache/],
];

function categorize(name, section) {
	if (match(name, /^luci-i18n-/)) return 'i18n';
	if (match(name, /^lib/) || section == 'libs') return 'libs';
	for (let k in KEYWORDS) if (match(name, k[1])) return k[0];
	if (match(name, /^luci-theme-/) || section == 'themes') return 'themes';
	if (match(name, /^luci-(app|proto)-/) || section == 'applications' || section == 'protocols' && match(name, /^luci/)) return 'luciapps';
	if (match(name, /^kmod-/) || section in ['kernel', 'firmware', 'boot']) return 'drivers';
	if (section in ['lang', 'python', 'perl', 'lua', 'golang', 'devel', 'frameworks']) return 'dev';
	if (section in ['multimedia', 'sound', 'video', 'fonts']) return 'media';
	if (section in ['mail']) return 'web';
	if (section in ['net', 'ipv6', 'routing', 'protocols', 'network']) return 'network';
	if (section in ['utils', 'admin', 'system', 'services', 'config', 'package']) return 'utilities';
	return 'other';
}

// --- Catalogue ---

// Writes CAT: name \t version \t size \t category \t description
function build_catalogue() {
	core.ensure_dir(core.RUN);
	let raw = CAT + '.raw';
	if (apk()) {
		let q = "apk query --available --fields name,version,installed-size,origin,description '*' 2>/dev/null";
		let awk = `awk '/^Name: /{n=substr($0,7)} /^Version: /{v=substr($0,10)} /^Installed-Size: /{s=substr($0,17)} /^Origin: /{o=substr($0,9)} /^Description: /{d=substr($0,14); gsub(/\\t/," ",d); print n "\\t" v "\\t" s "\\t" o "\\t" d; n=v=s=o=d=""}'`;
		system(sprintf('%s | %s > %s', q, awk, raw));
		if (+trim(core.sh('wc -l < ' + raw)) < 10) {
			system('apk update >/dev/null 2>&1');
			system(sprintf('%s | %s > %s', q, awk, raw));
		}
	} else {
		let lists = "opkg list 2>/dev/null | awk -F ' - ' '{d=$3; for(i=4;i<=NF;i++) d=d \" - \" $i; print $1 \"\\t\" $2 \"\\t0\\t\\t\" d}'";
		system(sprintf('%s > %s', lists, raw));
		if (+trim(core.sh('wc -l < ' + raw)) < 10) {
			system('opkg update >/dev/null 2>&1');
			system(sprintf('%s > %s', lists, raw));
		}
	}
	// Turn the source section into a store category.
	let out = fs.open(CAT + '.tmp', 'w');
	let src = fs.open(raw, 'r');
	let line;
	while ((line = src.read('line')) != null && length(line)) {
		let f = split(rtrim(line, '\n'), '\t');
		if (length(f) < 5) continue;
		let parts = split(f[3], '/');
		let section = length(parts) >= 2 ? parts[length(parts) - 2] : '';
		out.write(join('\t', [f[0], f[1], f[2], categorize(f[0], section), f[4]]) + '\n');
	}
	src.close(); out.close();
	fs.unlink(raw);
	fs.rename(CAT + '.tmp', CAT);
}

function catalogue_ready() {
	let st = fs.stat(CAT);
	if (!st || core.now() - st.mtime > CAT_MAX_AGE || st.size < 100) build_catalogue();
}

function parse_line(line) {
	let f = split(line, '\t');
	if (length(f) < 5) return null;
	return { name: f[0], version: f[1], size: +f[2] || 0, category: f[3], description: f[4] };
}

// Installed packages: name -> version.
function installed_map() {
	let out = {};
	let txt = apk()
		? core.sh("apk query --installed --fields name,version '*' 2>/dev/null | awk '/^Name: /{n=substr($0,7)} /^Version: /{print n \" \" substr($0,10)}'")
		: core.sh("opkg list-installed 2>/dev/null | awk -F ' - ' '{print $1 \" \" $2}'");
	for (let line in split(txt, '\n')) {
		let f = split(trim(line), ' ');
		if (length(f) >= 2) out[f[0]] = f[1];
	}
	return out;
}

// Upgradable packages: name -> { from, to }.
function upgradable_map() {
	let out = {};
	if (apk()) {
		for (let line in split(core.sh('apk list --upgradable 2>/dev/null'), '\n')) {
			let m = match(line, /^([^ ]+)-([^- ]+-r[0-9]+) .*\[upgradable from: ([^ ]+)-([^- ]+-r[0-9]+)\]/);
			if (m) out[m[1]] = { from: m[4], to: m[2] };
		}
	} else {
		for (let line in split(core.sh('opkg list-upgradable 2>/dev/null'), '\n')) {
			let f = split(line, ' - ');
			if (length(f) >= 3) out[trim(f[0])] = { from: trim(f[1]), to: trim(f[2]) };
		}
	}
	return out;
}

function decorate(p, inst, upg) {
	p.installed = p.name in inst;
	if (p.installed) p.installed_version = inst[p.name];
	if (upg[p.name]) p.update = upg[p.name];
	p.protected = is_protected(p.name);
	return p;
}

// Curated picks, shown only when the router's repositories have them.
const FEATURED = [
	['Ad blocking & privacy', ['adguardhome', 'adblock-fast', 'https-dns-proxy', 'luci-app-https-dns-proxy', 'banip']],
	['VPN', ['wireguard-tools', 'luci-proto-wireguard', 'openvpn-openssl', 'luci-app-openvpn']],
	['Speed & gaming', ['sqm-scripts', 'luci-app-sqm', 'irqbalance', 'luci-app-upnp']],
	['Handy tools', ['nano', 'htop', 'curl', 'tcpdump', 'iperf3', 'mtr', 'bind-dig', 'etherwake']],
	['Monitoring', ['nlbwmon', 'luci-app-nlbwmon', 'vnstat2', 'luci-app-vnstat2', 'luci-app-statistics']],
	['Storage & sharing', ['block-mount', 'kmod-usb-storage', 'ksmbd-server', 'luci-app-ksmbd']],
	['Router web pages', ['luci-app-ttyd', 'luci-theme-material', 'luci-app-attendedsysupgrade']],
];

function featured(inst, upg) {
	catalogue_ready();
	let want = {};
	for (let g in FEATURED) for (let n in g[1]) want[n] = true;
	let found = {};
	let pat = join('\n', map(keys(want), (n) => '^' + replace(n, /[.+]/g, '\\&') + '\t'));
	let pf = core.RUN + '/pkgpat';
	fs.writefile(pf, pat + '\n');
	for (let line in split(core.sh(sprintf('grep -E -f %s %s', pf, CAT)), '\n')) {
		let p = parse_line(line);
		if (p && want[p.name]) found[p.name] = p;
	}
	fs.unlink(pf);
	inst ??= installed_map();
	upg ??= upgradable_map();
	let groups = [];
	for (let g in FEATURED) {
		let items = [];
		for (let n in g[1]) if (found[n]) push(items, decorate(found[n], inst, upg));
		if (length(items)) push(groups, { title: g[0], packages: items });
	}
	let st = fs.stat(CAT);
	return { manager: apk() ? 'apk' : 'opkg', groups, catalogue_age: st ? core.now() - st.mtime : null,
		total: +trim(core.sh('wc -l < ' + CAT)) };
}

function installed() {
	catalogue_ready();
	let inst = installed_map(), upg = upgradable_map();
	let desc = {};
	// Descriptions for installed packages from the catalogue.
	let pf = core.RUN + '/pkgpat';
	fs.writefile(pf, join('\n', map(keys(inst), (n) => n + '\t')) + '\n');
	for (let line in split(core.sh(sprintf("grep -F -f %s %s", pf, CAT)), '\n')) {
		let p = parse_line(line);
		if (p && (p.name in inst)) desc[p.name] = p;
	}
	fs.unlink(pf);
	let out = [];
	for (let n in sort(keys(inst))) {
		let p = desc[n] ?? { name: n, version: inst[n], size: 0, description: '' };
		push(out, decorate({ ...p }, inst, upg));
	}
	return { packages: out };
}

// Updating single packages can leave a mix of versions that breaks the
// router (OpenWrt recommends firmware upgrades), so it's off unless the
// owner turns it on.
function updates_allowed() { return core.cursor().get('doorman', 'main', 'pkg_updates') == '1'; }

function set_updates_allowed(on) {
	let c = core.cursor();
	c.set('doorman', 'main', 'pkg_updates', on ? '1' : '0');
	c.commit('doorman');
	return { ok: true, allowed: !!on };
}

function updates() {
	let upg = upgradable_map();
	let out = [];
	for (let n in sort(keys(upg)))
		push(out, { name: n, from: upg[n].from, to: upg[n].to, protected: is_protected(n),
			core: !!match(n, /^(kernel|kmod-.*|base-files|libc|busybox|procd.*|netifd|ubus.*|apk.*|opkg)$/s) });
	return { updates: out, allowed: updates_allowed() };
}

// Router flash: total, used and free (KB).
function storage() {
	let f = split(replace(trim(core.sh('df -k ' + core.disk() + ' 2>/dev/null | tail -1')), /\s+/g, ' '), ' ');
	if (length(f) < 4) return null;
	return { total_kb: +f[1], used_kb: +f[2], free_kb: +f[3] };
}

// --- Third-party LuCI themes (not in OpenWrt's repositories) ---
//
// Popular themes published as packages on their GitHub release pages. They
// aren't signed by OpenWrt, so the app warns before installing one. The
// latest release is looked up at most every 6 hours.

// Maintained themes that publish both .apk (OpenWrt 25+) and .ipk (older)
// packages on GitHub. Themes OpenWrt itself carries are left out.
const THIRD_PARTY = [
	{ name: 'luci-theme-argon', repo: 'jerrykuku/luci-theme-argon', title: 'Argon',
	  description: 'The most popular LuCI theme: clean layout, photo login page, dark mode.' },
	{ name: 'luci-theme-alpha', repo: 'derisamedia/luci-theme-alpha', title: 'Alpha',
	  description: 'Glass-style theme with a dashboard look.' },
	{ name: 'luci-theme-vantage', repo: 'anothaDev/luci-theme-vantage', title: 'Vantage',
	  description: 'From-scratch modern theme with a live dashboard.' },
	{ name: 'luci-theme-aurora', repo: 'eamonxg/luci-theme-aurora', title: 'Aurora',
	  description: 'Modern theme built with Vite and Tailwind CSS.' },
	{ name: 'luci-theme-proton2025', repo: 'ChesterGoodiny/luci-theme-proton2025', title: 'Proton2025',
	  description: 'Modern theme with a clean UI and dark design.' },
	{ name: 'luci-theme-carbon', repo: 'mrjoechen/luci-theme-carbon', title: 'Carbon',
	  description: 'Clean glass-style theme with a dashboard.' },
	{ name: 'luci-theme-7dollar', repo: 'itsmaiGe/luci-theme-7dollar', title: '7dollar',
	  description: 'Simple, lightweight theme.' },
	{ name: 'luci-theme-glass', repo: 'rchen14b/luci-theme-glass', title: 'Glass',
	  description: 'Apple-inspired frosted-glass theme.' },
	{ name: 'luci-theme-shadcn', repo: 'eamonxg/luci-theme-shadcn', title: 'shadcn',
	  description: 'Modern theme inspired by shadcn/ui.' },
	{ name: 'luci-theme-fluent', repo: 'LazuliKao/luci-theme-fluent', title: 'Fluent',
	  description: 'Microsoft Fluent 2 style theme.' },
	{ name: 'luci-theme-material3', repo: 'KawaiiHachimi/luci-theme-material3', title: 'Material 3',
	  description: 'Material Design 3 look, based on the Bootstrap theme.' },
	{ name: 'luci-theme-liquid', repo: 'zzsj0928/luci-theme-liquid', title: 'Liquid',
	  description: 'macOS-style "liquid glass" theme.' },
	{ name: 'luci-theme-uniwrt', repo: 'ox1d3x3/uniwrt-luci', title: 'UniWrt',
	  description: 'Theme inspired by UniFi OS.' },
];
// Doorman's own router package: updated from its GitHub releases like the
// themes above, but not listed in the Store.
const SELF = { name: 'doorman', repo: 'darsaliq00/doorman', title: 'Doorman', description: 'Router side of Doorman.' };
// Doorman's web app (http://doorman.lan): listed in the Store, installed and
// updated from Doorman's own GitHub releases.
const WEB = { name: 'doorman-web', repo: 'darsaliq00/doorman', title: 'Doorman in the browser', own: true, category: 'web',
	description: 'Doorman in the browser: open http://doorman.lan on any computer or phone at home and sign in with the router password. Everything the app does, on a bigger screen.' };
const ALL_TP = [...THIRD_PARTY, SELF, WEB];
const TP_CACHE = core.RUN + '/pkg_thirdparty.json';

const TP_AGE = 6 * 3600;     // ask GitHub again when an answer is this old,
const TP_RETRY = 600;        // or this long after it didn't answer

// The installed version of Doorman ('' when it can't be told).
function own_version() {
	let v = trim(fs.readfile('/usr/share/doorman/version') ?? '');
	return length(v) ? v : replace(trim(core.sh(apk()
		? "apk query --fields version doorman 2>/dev/null | sed -n 's/^Version: //p'"
		: "opkg status doorman 2>/dev/null | sed -n 's/^Version: //p'")), /-r?[0-9]+$/, '');
}

// The files in the newest release of each repository above, from GitHub:
// repo -> { time (of the answer), tried, files: [{ name, size, url }] }.
// GitHub answers 60 questions an hour for one internet address, which some
// providers share between many homes. So a repository is asked about only when
// its answer is old, or now for the one named in again, and when GitHub
// doesn't answer, what it said before is kept.
function releases(again) {
	let load = () => { let c = core.read_json(TP_CACHE, null); return c?.v == 3 ? c.repos : {}; };
	let known = load(), now = core.now(), due = {};
	for (let t in ALL_TP) {
		let k = known[t.repo], tried = now - (k?.tried ?? 0);
		if (t.repo == again ? tried >= 60 : (now - (k?.time ?? 0) >= TP_AGE && tried >= TP_RETRY)) due[t.repo] = true;
	}
	if (!length(due)) return known;
	// All at once, each answer to its own file. The folder is this process's
	// own: the app's Home and Store may be asking at the same moment.
	let dir = core.RUN + '/tp.' + fs.readlink('/proc/self');
	core.ensure_dir(dir);
	let jobs = '';
	for (let i, repo in keys(due))
		jobs += sprintf('uclient-fetch -q -T 15 -O %s/%d.json %s >/dev/null 2>&1 &\n', dir, i,
			core.shq('https://api.github.com/repos/' + repo + '/releases/latest'));
	system(jobs + 'wait');
	known = load();
	for (let i, repo in keys(due)) {
		let rel = core.read_json(sprintf('%s/%d.json', dir, i), null);
		known[repo] = rel?.assets
			? { time: now, tried: now, files: map(rel.assets, (a) => ({ name: a.name, size: a.size, url: a.browser_download_url })) }
			: { ...(known[repo] ?? {}), tried: now };
	}
	system('rm -rf ' + dir);
	core.write_json(TP_CACHE, { v: 3, repos: known });
	return known;
}

function third_party_info(again) {
	let known = releases(again), ext = apk() ? '.apk' : '_all.ipk', items = [];
	for (let t in ALL_TP) {
		let files = known[t.repo]?.files, file = null;
		for (let f in files ?? []) {
			let rest = substr(f.name, length(t.name));
			if (!file && index(f.name, t.name) == 0 && match(rest, /^[-_][0-9]/) &&
			    substr(f.name, -length(ext)) == ext) file = f;
		}
		// Every release of Doorman has the web app that goes with it, under a
		// known name: it can be installed without GitHub's list too.
		let v = !files && t.name == WEB.name ? own_version() : '';
		if (length(v)) {
			let n = t.name + (apk() ? '-' : '_') + v + '-r1' + ext;
			file = { name: n, size: 0, url: sprintf('https://github.com/%s/releases/download/v%s/%s', t.repo, v, n) };
		}
		// Version from the file name: name-1.2.0-r1.apk / name_1.2.0-1_all.ipk
		let ver = file ? substr(file.name, length(t.name) + 1, length(file.name) - length(t.name) - 1 - length(ext)) : null;
		push(items, { name: t.name, title: t.title, repo: t.repo, description: t.description, version: ver,
			category: t.category ?? 'themes', own: !!t.own, answered: !!files,
			size: file?.size ?? 0, url: file?.url ?? null, file: file?.name ?? null });
	}
	return items;
}

// Shell command that downloads url to file f, then "&& ". curl when it's
// there (uclient-fetch sometimes times out on GitHub's download servers).
function download_cmd(f, url) {
	return fs.stat('/usr/bin/curl')
		? sprintf('curl -fsSL --retry 2 -m 120 -o %s %s && ', core.shq(f), core.shq(url))
		: sprintf('uclient-fetch -T 60 -O %s %s && ', core.shq(f), core.shq(url));
}

function third_party(name) {
	for (let t in ALL_TP) if (t.name == name) {
		for (let i in third_party_info()) if (i.name == name) return i;
	}
	return null;
}

// A newer GitHub release than the installed version counts as an update.
function tp_update(p, i) {
	let have = replace(p.installed_version ?? '', /[-_]r?[0-9]+$/, '');
	if (p.installed && i.url && i.version && have != replace(i.version, /[-_]r?[0-9]+$/, ''))
		p.update = { from: p.installed_version, to: i.version };
	return p;
}

function third_party_packages(inst, upg, cat) {
	let out = [];
	// OpenWrt's own repositories win when they carry the same package.
	let official = {};
	for (let line in split(core.sh(sprintf("grep -o '^luci-theme-[^\t]*' %s", CAT)), '\n')) official[line] = true;
	for (let i in third_party_info()) {
		if (official[i.name] || i.name == SELF.name) continue;
		if (cat && (i.category ?? 'themes') != cat) continue;
		if (!i.url && !(i.name in inst)) continue;      // no package for this router's package manager
		let p = { name: i.name, version: i.version ?? '', size: i.size, category: i.category ?? 'themes', description: i.description };
		if (i.own) p.title = i.title; else p.third_party = { repo: i.repo, title: i.title };
		push(out, tp_update(decorate(p, inst, upg), i));
	}
	return out;
}

// Search names and descriptions. Name matches come first.
function search(q, limit) {
	catalogue_ready();
	q = lc(trim('' + (q ?? '')));
	if (length(q) < 2) return { error: 'type at least 2 letters' };
	if (!match(q, /^[a-z0-9 ._+-]+$/s)) return { error: 'letters, digits and . _ + - only' };
	limit = min(max(int(limit ?? 60), 10), 200);
	let lines = split(core.sh(sprintf("grep -iF -- %s %s | head -n 600", core.shq(q), CAT)), '\n');
	let byname = [], bydesc = [];
	for (let line in lines) {
		let p = parse_line(line);
		if (!p) continue;
		if (index(lc(p.name), q) >= 0) push(byname, p); else push(bydesc, p);
	}
	sort(byname, (a, b) => (index(lc(a.name), q) - index(lc(b.name), q)) || (length(a.name) - length(b.name)));
	let inst = installed_map(), upg = upgradable_map();
	let all = map(slice([ ...byname, ...bydesc ], 0, limit), (p) => decorate(p, inst, upg));
	// Doorman's web app, found by "doorman", "web", "browser" and the like.
	let own = filter(third_party_packages(inst, upg, 'web'), (p) => index(lc(p.name + ' ' + p.title + ' ' + p.description), q) >= 0);
	return { query: q, results: [ ...own, ...all ] };
}

function details(name) {
	if (!good_name(name)) return { error: 'bad package name' };
	let tp = third_party(name);
	if (tp) {
		let inst = installed_map();
		if (!tp.url && !(name in inst)) return { error: tp.answered ? 'no package for this router on ' + tp.repo
			: 'GitHub did not answer, so there is nothing to download yet. Check that the router is online and try again in 10 minutes' };
		let p = { name, version: tp.version ?? '', size: tp.size, license: tp.own ? 'GPL-3.0-or-later' : '', depends: tp.own ? ['doorman'] : [],
			url: 'https://github.com/' + tp.repo, description: tp.description };
		if (tp.own) p.title = tp.title; else p.third_party = { repo: tp.repo, title: tp.title };
		p = decorate(p, inst, upgradable_map());
		tp_update(p, tp);
		p.storage = storage();
		return p;
	}
	catalogue_ready();
	let p = null;
	if (apk()) {
		let txt = core.sh(sprintf("apk query --available --fields name,version,installed-size,license,depends,url,description --match name %s 2>/dev/null", core.shq(name)));
		let cur = {};
		for (let line in split(txt, '\n')) {
			let m = match(line, /^([A-Za-z-]+): (.*)$/s);
			if (!m) continue;
			let k = lc(m[1]);
			if (k == 'name' && cur.name && cur.name == name) break;
			if (k == 'depends') { cur.depends ??= []; push(cur.depends, m[2]); }
			else cur[k] = m[2];
		}
		if (cur.name == name)
			p = { name, version: cur.version, size: +cur['installed-size'] || 0, license: cur.license ?? '',
				url: cur.url ?? '', depends: cur.depends ?? [], description: cur.description ?? '' };
	} else {
		let txt = core.sh('opkg info ' + core.shq(name) + ' 2>/dev/null');
		let g = (k) => { let m = match(txt, regexp('(^|\\n)' + k + ': ([^\\n]*)')); return m ? m[2] : ''; };
		if (length(g('Package')))
			p = { name, version: g('Version'), size: +g('Installed-Size') || 0, license: g('License'),
				url: '', depends: split(g('Depends'), ', '), description: g('Description') };
	}
	if (!p) {
		let line = trim(core.sh(sprintf("grep -m1 '^%s\t' %s", replace(name, /[.+]/g, '\\&'), CAT)));
		p = parse_line(line);
		if (!p) return { error: 'no such package' };
	}
	p = decorate(p, installed_map(), upgradable_map());
	p.storage = storage();      // shown when confirming an install
	return p;
}

// --- Install / remove / update, one at a time, in the background ---

function free_kb() {
	let f = split(replace(trim(core.sh('df -k ' + core.disk() + ' 2>/dev/null | tail -1')), /\s+/g, ' '), ' ');
	return length(f) >= 4 ? +f[3] : null;
}

// The queue: one package at a time, like an app store. Each item has its own
// small shell script (RUN/pkgq/N.sh); a runner works through them in order
// and writes each one's state. apk reports bytes through --progress-fd, which
// gives a real percentage while it downloads; opkg only says what it's doing.
const Q = core.RUN + '/pkgq';

const RUNNER = '#!/bin/sh\n' +
	'Q="$1"; LOG="$2"; DONE="$3"\n' +
	'fails=0\n' +
	'while :; do\n' +
	'	i=0\n' +
	'	while [ -f "$Q/$i.sh" ]; do\n' +
	'		if [ -s "$Q/$i.state" ]; then i=$((i+1)); continue; fi\n' +
	'		if [ -f "$Q/cancel" ]; then echo cancelled > "$Q/$i.state"; i=$((i+1)); continue; fi\n' +
	'		echo running > "$Q/$i.state"\n' +
	'		echo "== $(cat "$Q/$i.title" 2>/dev/null)" >> "$LOG"\n' +
	'		I=$i Q="$Q" sh "$Q/$i.sh" 3>"$Q/$i.prog" >> "$LOG" 2>&1\n' +
	'		if [ $? = 0 ]; then echo done > "$Q/$i.state"; else echo failed > "$Q/$i.state"; fails=$((fails+1)); fi\n' +
	'		i=$((i+1))\n' +
	'	done\n' +
	'	# Something added while the last one ran? Go round again.\n' +
	'	n=0; more=0\n' +
	'	while [ -f "$Q/$n.sh" ]; do [ -s "$Q/$n.state" ] || more=1; n=$((n+1)); done\n' +
	'	[ $more = 1 ] || break\n' +
	'done\n' +
	'[ $fails = 0 ] && echo 0 > "$DONE" || echo 1 > "$DONE"\n';

function file_size(f) { return fs.stat(f)?.size ?? 0; }

// Last "done/total stage" line apk wrote to the progress file.
function apk_progress(f) {
	let lines = filter(split(fs.readfile(f) ?? '', '\n'), (l) => length(l));
	let m = length(lines) ? match(lines[-1], /^([0-9]+)\/([0-9]+)/) : null;
	return m ? { done: +m[1], total: +m[2] } : null;
}

function item_status(n, it, log) {
	let st = trim(fs.readfile(sprintf('%s/%d.state', Q, n)) ?? '') || 'queued';
	let out = { name: it.name, action: it.action, state: st, phase: null, done: 0, total: 0, percent: null };
	if (st != 'running') return out;
	let phase = trim(fs.readfile(sprintf('%s/%d.phase', Q, n)) ?? '') || 'start';
	let p = apk_progress(sprintf('%s/%d.prog', Q, n));
	if (phase == 'download' && it.file) {
		// A GitHub package being downloaded with curl: compare with its size.
		out.done = file_size(it.file); out.total = it.size ?? 0;
	} else if (p && p.total > 0) {
		out.done = p.done; out.total = p.total;
		if (phase == 'download' && p.done >= p.total) phase = 'install';
	} else if (!apk() && phase == 'download' && match(log, /(Installing|Configuring|Upgrading) [^\n]*$/))
		phase = 'install';
	if (out.total > 0) out.percent = min(100, int(out.done * 100 / out.total));
	out.phase = phase;
	return out;
}

function job() {
	let j = core.read_json(JOB, null);
	if (!j) return { state: 'idle' };
	let log = fs.readfile(JOBLOG) ?? '';
	j.output = substr(log, -4000);
	if (j.state == 'running' && fs.stat(core.RUN + '/pkgjob.done')) {
		let rc = +trim(fs.readfile(core.RUN + '/pkgjob.done') ?? '1');
		j.state = rc == 0 ? 'done' : 'failed';
		j.finished = core.now();
		fs.unlink(core.RUN + '/pkgjob.done');
		fs.unlink(CAT);     // installed/available changed: rebuild next time
		for (let it in j.items ?? []) if (it.file) fs.unlink(it.file);
		core.event('package', { action: j.action, name: j.name, ok: rc == 0 });
	}
	let items = [];
	for (let n, it in j.items ?? []) push(items, item_status(n, it, substr(log, -300)));
	if (j.state != 'running') {
		// Keep the final states once the queue files are gone.
		if (length(items) && fs.stat(Q)) {
			core.write_json(JOB, { ...j, output: null, final: items });
			system('rm -rf ' + Q);
		}
		items = j.final ?? items;
	} else core.write_json(JOB, { ...j, output: null });
	j.items = items;
	delete j.final;
	let total = length(items);
	let finished = length(filter(items, (x) => x.state != 'queued' && x.state != 'running'));
	let cur = filter(items, (x) => x.state == 'running')[0];
	j.count = total; j.finished_count = finished;
	j.current = cur?.name ?? null;
	// Overall: finished items count whole, the running one by its percent.
	j.percent = total ? int((finished * 100 + (cur?.percent ?? 0)) / total) : null;
	return j;
}

// Shell that stops a queue item when installing or updating it would also
// upgrade core packages (kernel modules, firewall, ucode, libc...): those must
// change together, with a firmware upgrade, or the router can lose its
// firewall/NAT and stop giving devices internet.
function core_guard(action, name) {
	let sim = apk()
		? (action == 'update' ? 'apk upgrade --simulate ' : 'apk add --simulate ') + core.shq(name)
		: (action == 'update' ? 'opkg upgrade --noaction ' : 'opkg install --noaction ') + core.shq(name);
	return 'plan=$(' + sim + ' 2>&1) || { echo "$plan"; exit 1; }\n' +
		'core=$(echo "$plan" | sed -n -e \'s/^([ 0-9]*\\/[ 0-9]*) \\(Upgrading\\|Downgrading\\|Replacing\\) \\([^ ]*\\).*/\\2/p\' ' +
		'-e \'s/^Upgrading \\([^ ]*\\) on .*/\\1/p\' | grep -E ' + core.shq(PROTECTED_SRC) + ' | grep -vx ' + core.shq(name) + ' | tr "\\n" " ")\n' +
		'if [ -n "$core" ]; then echo "Not done: this would also upgrade core packages ($core). Update those together with a firmware upgrade."; exit 1; fi\n';
}

// Shell for one queue item. $Q and $I are set by the runner; fd 3 is the
// progress file.
function item_script(action, name) {
	let upd = apk() ? 'apk update' : 'opkg update';
	let refresh = sprintf('[ -f "$Q/updated" ] || { echo update > "$Q/$I.phase"; %s && touch "$Q/updated"; }\n', upd);
	let phase = (p) => sprintf('echo %s > "$Q/$I.phase"\n', p);
	let tp = (action == 'install' || action == 'update') ? third_party(name) : null;
	if (tp?.url) {
		// Download the release package, then install it with its dependencies
		// from the normal repositories. Not signed by OpenWrt: the app asked first.
		let f = '/tmp/' + tp.file;
		return { file: f, size: tp.size, sh: refresh + phase('download') +
			replace(download_cmd(f, tp.url), / && $/, '') + ' || exit 1\n' + phase('install') +
			(apk() ? core.apk_file() + '--progress-fd 3 '
				: (action == 'update' ? 'opkg install --force-reinstall ' : 'opkg install ')) + core.shq(f) +
			'\nrc=$?; rm -f ' + core.shq(f) + '; exit $rc\n' };
	}
	if (action == 'install')
		return { sh: refresh + core_guard(action, name) + phase('download') + (apk() ? 'apk add --progress-fd 3 ' : 'opkg install ') + core.shq(name) + '\n' };
	if (action == 'update')
		return { sh: refresh + core_guard(action, name) + phase('download') + (apk() ? 'apk upgrade --progress-fd 3 ' : 'opkg upgrade ') + core.shq(name) + '\n' };
	if (action == 'remove') {
		let sh = phase('remove') + (apk() ? 'apk del --progress-fd 3 ' : 'opkg remove ') + core.shq(name) + '\n';
		// Removing the theme LuCI uses would leave LuCI without one: go back to Bootstrap.
		if (match(name, /^luci-theme-/))
			sh += 'rc=$?; t=$(uci -q get luci.main.mediaurlbase); ' +
				'if [ -n "$t" ] && [ ! -d "/www$t" ]; then uci set luci.main.mediaurlbase=/luci-static/bootstrap; ' +
				'uci commit luci; echo "LuCI theme set back to Bootstrap"; fi; exit $rc\n';
		return { sh };
	}
	if (action == 'refresh') return { sh: phase('update') + upd + '\n' };
	return { error: 'unknown action' };
}

// Add items to the queue, starting the runner when nothing is running.
function enqueue(list) {
	let j = core.read_json(JOB, null);
	let running = j?.state == 'running' && !fs.stat(core.RUN + '/pkgjob.done') && !!fs.stat(Q);
	if (running) {
		for (let n, it in j.items)
			for (let x in list)
				if (it.name == x.name && !fs.stat(sprintf('%s/%d.state', Q, n)))
					return { error: x.name + ' is already in the queue' };
	} else {
		system('rm -rf ' + Q);
		fs.unlink(core.RUN + '/pkgjob.done');
		fs.writefile(JOBLOG, '');
		j = { state: 'running', action: list[0].action, started: core.now(), items: [] };
	}
	core.ensure_dir(Q);
	for (let x in list) {
		let n = length(j.items);
		fs.writefile(sprintf('%s/%d.title', Q, n), x.action + ' ' + x.name);
		fs.writefile(sprintf('%s/%d.sh', Q, n), x.sh);
		push(j.items, { name: x.name, action: x.action, file: x.file ?? null, size: x.size ?? 0 });
	}
	j.name = join(' ', map(j.items, (x) => x.name));
	core.write_json(JOB, j);
	if (!running) {
		fs.writefile(Q + '/run.sh', RUNNER);
		system(sprintf("(sh %s/run.sh %s %s %s/pkgjob.done) </dev/null >/dev/null 2>&1 &", Q, Q, JOBLOG, core.RUN));
	}
	return { ok: true, started: !running, queued: running, action: list[0].action, name: join(' ', map(list, (x) => x.name)) };
}

// Install a Doorman router package sent from the app (a manual update with a
// file downloaded on the phone). Only Doorman's own package files.
function upload(name, data) {
	let m = match('' + name, /^doorman[-_][0-9][0-9.]*-r[0-9]+(_all)?\.(apk|ipk)$/s);
	if (!m) return { error: 'pick a Doorman router package: doorman-X.Y.Z-r1.apk or doorman_X.Y.Z-r1_all.ipk' };
	if ((m[2] == 'apk') != apk())
		return { error: apk() ? 'this router needs the .apk package (OpenWrt 25 and newer)' : 'this router needs the .ipk package (OpenWrt 24.10 and older)' };
	let bin = b64dec('' + (data ?? ''));
	if (!bin || length(bin) < 1000) return { error: 'the file is empty or damaged' };
	let f = '/tmp/' + name;
	fs.writefile(f, bin);
	// Without the package feeds first: the router may be offline, and nothing
	// else is needed unless a new version asks for another package.
	let inst = apk() ? core.apk_file() + '--no-network ' + core.shq(f) + ' || ' + core.apk_file() + '--progress-fd 3 '
		: 'opkg install --force-reinstall ';
	return enqueue([{ action: 'update', name: 'doorman', file: f, size: length(bin),
		sh: 'echo install > "$Q/$I.phase"\n' + inst + core.shq(f) + '\nrc=$?; rm -f ' + core.shq(f) + '; exit $rc\n' }]);
}

// Stop after the package being worked on now; the rest are skipped.
function cancel() {
	if (job().state != 'running') return { ok: true, nothing: true };
	fs.writefile(Q + '/cancel', '1');
	return { ok: true };
}

// Check one item and build its script.
function plan(action, name, many) {
	if (!good_name(name)) return { error: 'bad package name' };
	if (action == 'install') {
		let d = details(name);
		if (d.error) return d;
		if (d.installed) return { skip: true };
		let free = free_kb();
		if (free != null && d.size > 0 && d.size / 1024 + 512 > free)
			return { error: sprintf('not enough space for %s: needs about %d KB, %d KB free', name, d.size / 1024, free) };
	} else if (action == 'remove') {
		if (is_protected(name)) return { error: name + ' is a core package and can\'t be removed from the app' };
		// DNS that goes through AdGuard Home must come back to dnsmasq first.
		if (name == 'adguardhome') require('doorman.adguard').unwire();
	} else if (action == 'update') {
		if (name != 'doorman' && !updates_allowed())
			return { error: 'package updates are turned off (Store → settings). OpenWrt recommends a firmware upgrade instead' };
		if (is_protected(name) && name != 'doorman')
			return { error: name + ' is a core package: update it with a firmware upgrade' };
	} else return { error: 'unknown action' };
	let s = item_script(action, name);
	if (s.error) return s;
	return { action, name, ...s };
}

function start(action, name) {
	// Several packages at once ("a b c") are queued one after another.
	if (action == 'refresh') return enqueue([{ action, name: 'package lists', ...item_script('refresh', '') }]);
	let names = filter(split(trim('' + (name ?? '')), /[ ,]+/), (n) => length(n));
	if (!length(names)) return { error: 'bad package name' };
	let list = [];
	for (let n in names) {
		let p = plan(action, n, length(names) > 1);
		if (p.error) return p;
		if (!p.skip) push(list, p);
	}
	if (!length(list)) return { ok: true, nothing: true, note: 'already installed' };
	return enqueue(list);
}

// --- Store home: storage, top picks, updates, categories ---

// No download counts exist for OpenWrt packages, so "Top" is a hand-picked
// list of what people install most on home routers.
const TOP = ['luci-app-sqm', 'wireguard-tools', 'luci-proto-wireguard', 'adguardhome', 'adblock-fast',
	'https-dns-proxy', 'luci-app-upnp', 'nano', 'htop', 'tcpdump', 'iperf3', 'nlbwmon', 'luci-app-nlbwmon',
	'ksmbd-server', 'luci-app-ksmbd', 'luci-app-attendedsysupgrade', 'luci-theme-material', 'tailscale',
	'banip', 'vnstat2', 'curl', 'luci-app-ttyd', 'etherwake', 'mosquitto-ssl'];

function by_names(names) {
	let want = {};
	for (let n in names) want[n] = true;
	let pf = core.RUN + '/pkgpat';
	fs.writefile(pf, join('\n', map(names, (n) => n + '\t')) + '\n');
	let found = {};
	for (let line in split(core.sh(sprintf('grep -F -f %s %s', pf, CAT)), '\n')) {
		let p = parse_line(line);
		if (p && want[p.name]) found[p.name] = p;
	}
	fs.unlink(pf);
	return found;
}

function home() {
	catalogue_ready();
	let inst = installed_map(), upg = upgradable_map();
	let found = by_names(TOP);
	let top = [];
	for (let n in TOP) if (found[n]) push(top, decorate(found[n], inst, upg));

	let upnames = keys(upg);
	let ufound = length(upnames) ? by_names(upnames) : {};
	let updates = [];
	for (let n in sort(upnames)) {
		let p = ufound[n] ?? { name: n, version: upg[n].to, size: 0, category: '', description: '' };
		push(updates, decorate({ ...p }, inst, upg));
	}

	// Category counts in one pass over the catalogue.
	let counts = {};
	for (let line in split(core.sh(sprintf("cut -f4 %s | sort | uniq -c", CAT)), '\n')) {
		let m = match(trim(line), /^([0-9]+) (.+)$/s);
		if (m) counts[m[2]] = +m[1];
	}
	let cats = [];
	for (let c in CATEGORIES)
		if (counts[c[0]]) push(cats, { id: c[0], title: c[1], icon: c[2], count: counts[c[0]] });

	let groups = featured(inst, upg).groups;
	// Doorman's own web app leads the Top list.
	let own = third_party_packages(inst, upg, 'web');
	top = [ ...own, ...top ];
	let tp = third_party_packages(inst, upg, 'themes');
	if (length(tp)) push(groups, { title: 'Router themes from GitHub (third-party)', packages: tp });
	// Updates of the packages from GitHub (the themes and Doorman's web app).
	for (let p in [...own, ...tp]) if (p.update) push(updates, p);

	return {
		manager: apk() ? 'apk' : 'opkg', total: +trim(core.sh('wc -l < ' + CAT)),
		storage: storage(), top, updates, categories: cats, groups, updates_allowed: updates_allowed(),
	};
}

function category(id, limit) {
	catalogue_ready();
	let c = null;
	for (let x in CATEGORIES) if (x[0] == id) c = x;
	if (!c) return { error: 'no such category' };
	limit = min(max(int(limit ?? 300), 20), 1000);
	let inst = installed_map(), upg = upgradable_map();
	let out = [];
	for (let line in split(core.sh(sprintf("awk -F'\\t' '$4==\"%s\"' %s", id, CAT)), '\n')) {
		let p = parse_line(line);
		if (p) push(out, decorate(p, inst, upg));
	}
	if (id == 'themes' || id == 'web') out = [ ...out, ...third_party_packages(inst, upg, id) ];
	// Installed first, then apps before kernel modules, then the shorter
	// (usually main) names.
	let km = (p) => match(p.name, /^kmod-/) ? 1 : 0;
	sort(out, (a, b) => (b.installed - a.installed) || (km(a) - km(b)) || (length(a.name) - length(b.name)) || (a.name < b.name ? -1 : 1));
	return { id, title: c[1], icon: c[2], total: length(out), packages: slice(out, 0, limit) };
}

// The installed router package and the newest one on GitHub.
function self_version(fresh) {
	let have = own_version();
	let latest = null;
	for (let i in third_party_info(fresh ? SELF.repo : null)) if (i.name == SELF.name) latest = i;
	let to = latest?.version ? replace(latest.version, /[-_]r?[0-9]+$/, '') : null;
	// Newer only: a router running a build ahead of the release isn't offered a downgrade.
	let newer = (x, y) => {
		let p = map(split(x, /[.-]/), (n) => +n), q = map(split(y, /[.-]/), (n) => +n);
		for (let i = 0; i < max(length(p), length(q)); i++)
			if ((p[i] ?? 0) != (q[i] ?? 0)) return (p[i] ?? 0) > (q[i] ?? 0);
		return false;
	};
	return { installed: have, latest: to, update: !!(to && length(have) && newer(to, have)), size: latest?.size ?? 0 };
}

return { upload, updates_allowed, set_updates_allowed, THIRD_PARTY, self_version, search, featured, installed, updates, details, job, start, cancel, is_protected, home, category, storage };
