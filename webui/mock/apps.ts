// The pretend router's Store, AdGuard Home and VPN. Made up for development;
// shapes match router/doorman/pkgs.uc, adguard.uc and vpn.uc.

type Who = { id: string; name: string; role: 'owner' | 'admin' | 'viewer' };
type Reply = [number, unknown];
type Pkg = { name: string; version: string; size: number; category: string; description: string; installed: boolean; installed_version: string | null; protected: boolean; update?: { from: string; to: string } };

const now = () => Math.floor(Date.now() / 1000);
const P = (name: string, category: string, description: string, size: number, installed = false, version = '1.0.0-r1', update?: string, prot = false): Pkg =>
  ({ name, version: update ?? version, size, category, description, installed, installed_version: installed ? version : null, protected: prot, ...(update ? { update: { from: version, to: update } } : {}) });

const PKGS: Pkg[] = [
  P('adguardhome', 'privacy', 'Free and open source, powerful network-wide ads and trackers blocking DNS server.', 8326 * 1024, true, '1.0.1-r2'),
  P('adblock', 'privacy', 'Blocks ad and abuse domains with dnsmasq or unbound.', 1618 * 40, false, '4.5.11-r2'),
  P('https-dns-proxy', 'privacy', 'Lightweight DNS-over-HTTPS proxy.', 52 * 1024),
  P('wireguard-tools', 'vpn', 'WireGuard is a novel VPN that runs inside the Linux kernel. Userspace tools.', 40986, true, '1.0.20260223-r1'),
  P('openvpn-openssl', 'vpn', 'Open source VPN solution using OpenSSL.', 410 * 1024),
  P('tailscale', 'vpn', 'Zero config VPN built on WireGuard.', 9_800 * 1024, true, '1.86.2-r1', '1.88.1-r1'),
  P('sqm-scripts', 'speed', 'Smart Queue Management: keeps lag low while the line is busy.', 32 * 1024, true, '1.6.0-r1'),
  P('luci-app-sqm', 'speed', 'LuCI pages for SQM.', 4616, true, '26.288.56989'),
  P('nlbwmon', 'monitor', 'Counts data used by each device on the network.', 48 * 1024, true, '2023.02.25-r1'),
  P('vnstat2', 'monitor', 'Keeps a log of network traffic for the interfaces you pick.', 96 * 1024),
  P('etherwake', 'tools', 'Sends Wake-on-LAN packets to start computers.', 9 * 1024, true),
  P('mtr-json', 'tools', 'Traceroute and ping in one, to find where a connection slows down.', 64 * 1024),
  P('iperf3', 'tools', 'Measures the speed between two computers on the network.', 70 * 1024),
  P('ksmbd-server', 'storage', 'Shares a USB drive with Windows, Mac and phones (SMB).', 140 * 1024),
  P('minidlna', 'storage', 'Plays videos and music from a USB drive on TVs (DLNA).', 300 * 1024),
  P('curl', 'utilities', 'Downloads files over HTTP and HTTPS.', 120 * 1024, true, '8.14.1-r1'),
  P('busybox', 'utilities', 'The Swiss Army Knife of embedded Linux.', 61683 * 4, true, '1.37.0-r6', '1.37.0-r8', true),
  P('dnsmasq-full', 'network', 'DNS and DHCP server, all features.', 180 * 1024, true, '2.91-r1', undefined, true),
  P('luci-theme-argon', 'themes', 'A clean, modern theme for LuCI.', 380 * 1024),
  P('nano', 'shell', 'An easy text editor for the terminal.', 60 * 1024),
];
const CATS = [
  ['vpn', 'VPN'], ['privacy', 'Ad blocking & privacy'], ['speed', 'Speed & gaming'], ['tools', 'Network tools'], ['monitor', 'Monitoring & stats'],
  ['storage', 'Storage & sharing'], ['themes', 'Themes'], ['shell', 'Editors & shell'], ['network', 'Networking'], ['utilities', 'Utilities'],
];
const GROUPS: [string, string[]][] = [
  ['Ad blocking & privacy', ['adguardhome', 'adblock', 'https-dns-proxy']],
  ['VPN', ['wireguard-tools', 'tailscale', 'openvpn-openssl']],
  ['Speed & gaming', ['sqm-scripts', 'luci-app-sqm']],
  ['Handy tools', ['etherwake', 'mtr-json', 'iperf3', 'nano']],
  ['Storage & sharing', ['ksmbd-server', 'minidlna']],
];
const byName = (n: string) => PKGS.find((p) => p.name === n)!;
const storage = { total_kb: 111588, used_kb: 46704, free_kb: 60048 };

// One queue at a time, like the router: each item takes a few seconds.
let job: any = null;
function jobNow() {
  if (!job) return { state: 'idle' };
  const t = (Date.now() - job.started) / 1000, per = 5;
  const items = job.items.map((it: any, i: number) => {
    const s = t - i * per;
    if (s < 0) return { ...it, state: 'queued', phase: null, percent: null };
    if (s >= per) return { ...it, state: 'done', phase: null, percent: null };
    return { ...it, state: 'running', phase: s < per / 2 ? 'download' : 'install', percent: Math.round((s / per) * 100) };
  });
  const finished = items.filter((x: any) => x.state === 'done').length;
  const cur = items.find((x: any) => x.state === 'running');
  const state = finished === items.length ? 'done' : 'running';
  if (state === 'done' && !job.applied) {
    job.applied = true;
    for (const it of job.items) {
      const p = PKGS.find((x) => x.name === it.name);
      if (!p) continue;
      if (it.action === 'install') { p.installed = true; p.installed_version = p.version; }
      if (it.action === 'remove') { p.installed = false; p.installed_version = null; }
      if (it.action === 'update' && p.update) { p.installed_version = p.update.to; delete p.update; }
    }
  }
  const out = items.map((x: any) => `${x.state === 'done' ? 'OK' : x.state === 'running' ? '...' : '  '} ${x.action} ${x.name}`).join('\n');
  return { state, action: job.items[0].action, name: job.items[0].name, started: Math.floor(job.started / 1000), items, count: items.length, finished_count: finished,
    current: cur?.name ?? null, percent: Math.round((finished * 100 + (cur?.percent ?? 0)) / items.length), output: out };
}

// AdGuard Home
const agh = { protection: true, paused_until: 0, rules: [] as string[], filters: [
  { id: 1, name: 'AdGuard DNS filter', url: 'https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt', enabled: true, rules: 206438, updated: new Date(Date.now() - 3600e3).toISOString() },
  { id: 2, name: 'AdAway Default Blocklist', url: 'https://adguardteam.github.io/HostlistsRegistry/assets/filter_2.txt', enabled: false, rules: 6540, updated: new Date(Date.now() - 86400e3).toISOString() },
] };
const QUERY_DOMAINS = ['g.whatsapp.net', 'doubleclick.net', 'api.spotify.com', 'app-measurement.com', 'www.youtube.com', 'graph.instagram.com', 'ads.mopub.com', 'connectivitycheck.gstatic.com'];

// VPN
const vpns: any[] = [
  { id: 'dmvpn1', name: 'Proton US-FREE-24', on: false, server: '149.40.62.46', connected: false, last_handshake: 0, down: 0, up: 0, dns: '10.2.0.1', full: true, kill_switch: true, devices: 0 },
];

export async function appsAction(a: string, post: boolean, who: Who, body: () => Promise<any>, q: URLSearchParams, devices: any[]): Promise<Reply | null> {
  const GETS = ['pkg_home', 'pkg_featured', 'pkg_category', 'pkg_search', 'pkg_installed', 'pkg_updates', 'pkg_info', 'pkg_job', 'adguard', 'adguard_log', 'vpn'];
  const POSTS = ['pkg_install', 'pkg_remove', 'pkg_update', 'pkg_refresh', 'pkg_cancel', 'pkg_updates_set', 'adguard_set', 'adguard_filter', 'adguard_refresh', 'adguard_rule', 'adguard_setup', 'adguard_login', 'adguard_dns', 'vpn_add', 'vpn_set', 'vpn_delete'];
  if (!GETS.includes(a) && !POSTS.includes(a)) return null;
  if (POSTS.includes(a) !== post) return [405, { error: post ? 'use GET' : 'use POST' }];
  if (post && who.role === 'viewer') return [403, { error: 'view only: ask the owner to make this change' }];
  if (a === 'pkg_updates_set' && who.role !== 'owner') return [403, { error: 'only the owner can do this' }];
  const b = post ? await body() : {};
  await new Promise((r) => setTimeout(r, 250));

  switch (a) {
    case 'pkg_home': {
      const counts = Object.fromEntries(CATS.map(([id]) => [id, PKGS.filter((p) => p.category === id).length]));
      return [200, { manager: 'apk', total: 10975, storage, updates_allowed: true,
        top: PKGS.filter((p) => p.installed).slice(0, 6), updates: PKGS.filter((p) => p.update),
        categories: CATS.map(([id, title]) => ({ id, title, icon: '', count: counts[id] * 37 })),
        groups: GROUPS.map(([title, names]) => ({ title, packages: names.map(byName) })) }];
    }
    case 'pkg_featured': return [200, { manager: 'apk', total: 10975, catalogue_age: 7, groups: GROUPS.map(([title, names]) => ({ title, packages: names.map(byName) })) }];
    case 'pkg_category': {
      const c = CATS.find(([id]) => id === q.get('id'));
      if (!c) return [200, { error: 'no such category' }];
      const list = PKGS.filter((p) => p.category === c[0]);
      return [200, { id: c[0], title: c[1], icon: '', total: list.length, packages: list }];
    }
    case 'pkg_search': {
      const s = (q.get('q') ?? '').toLowerCase().trim();
      return [200, { query: s, results: s ? PKGS.filter((p) => p.name.includes(s) || p.description.toLowerCase().includes(s)) : [] }];
    }
    case 'pkg_installed': return [200, { packages: PKGS.filter((p) => p.installed) }];
    case 'pkg_updates': return [200, { allowed: true, updates: PKGS.filter((p) => p.update).map((p) => ({ name: p.name, from: p.update!.from, to: p.update!.to, protected: p.protected, core: p.protected })) }];
    case 'pkg_info': {
      const p = PKGS.find((x) => x.name === q.get('name'));
      if (!p) return [200, { error: 'no such package' }];
      return [200, { ...p, license: 'GPL-2.0-or-later', url: 'https://openwrt.org/packages/pkgdata/' + p.name, depends: ['libc'], storage }];
    }
    case 'pkg_job': return [200, jobNow()];
    case 'pkg_install': case 'pkg_remove': case 'pkg_update': {
      const action = a.slice(4);
      if (job && jobNow().state === 'running') return [200, { error: 'another package job is running' }];
      const names = String(b.name ?? '').split(/[ ,]+/).filter(Boolean);
      for (const n of names) {
        const p = PKGS.find((x) => x.name === n);
        if (!p) return [200, { error: 'no such package: ' + n }];
        if (action === 'remove' && p.protected) return [200, { error: n + ' is a core package and can\'t be removed from the app' }];
        if (action === 'update' && p.protected) return [200, { error: n + ' is a core package: update it with a firmware upgrade' }];
      }
      job = { started: Date.now(), items: names.map((name) => ({ name, action, done: 0, total: 0 })) };
      return [200, { ok: true, queued: names.length }];
    }
    case 'pkg_refresh': job = { started: Date.now(), items: [{ name: 'package lists', action: 'refresh' }] }; return [200, { ok: true }];
    case 'pkg_cancel': job = null; return [200, { ok: true }];
    case 'pkg_updates_set': return [200, { ok: true }];

    case 'adguard': {
      const paused = agh.paused_until > now() ? (agh.paused_until - now()) * 1000 : 0;
      return [200, { installed: true, running: true, port: 3000, connected: true, needs_setup: false, dns_port: 53, wired: true, version: '1.0.1',
        protection: agh.protection && !paused, paused_ms: paused, queries: 18342, blocked: 2214, avg_ms: 18.4, period: 'hours',
        top_blocked: [['doubleclick.net', 412], ['app-measurement.com', 301], ['graph.facebook.com', 188], ['ads.mopub.com', 97], ['analytics.tiktok.com', 61]].map(([name, count]) => ({ name, count })),
        top_clients: [['Pixel 8', 6120], ['Living room TV', 4410], ['MacBook Air', 3988], ['192.168.1.143', 1203]].map(([name, count]) => ({ name, count })),
        filters: agh.filters, user_rules: agh.rules.length }];
    }
    case 'adguard_log': {
      const n = Math.min(+(q.get('n') ?? 100), 100);
      return [200, { entries: Array.from({ length: n }, (_, i) => {
        const domain = QUERY_DOMAINS[i % QUERY_DOMAINS.length];
        const blocked = /doubleclick|measurement|mopub/.test(domain) || agh.rules.includes('||' + domain + '^');
        return { time: new Date(Date.now() - i * 41_000).toISOString(), domain, client: ['Pixel 8', 'Living room TV', 'MacBook Air'][i % 3], blocked, reason: blocked ? 'FilteredBlackList' : 'NotFilteredNotFound', rule: blocked ? '||' + domain + '^' : '' };
      }) }];
    }
    case 'adguard_set':
      agh.protection = !!b.enabled;
      agh.paused_until = !b.enabled && b.minutes > 0 ? now() + b.minutes * 60 : 0;
      if (agh.paused_until) agh.protection = true;
      return [200, { ok: true }];
    case 'adguard_filter': { const f = agh.filters.find((x) => x.url === b.url); if (!f) return [200, { error: 'no such filter list' }]; f.enabled = !!b.enabled; return [200, { ok: true }]; }
    case 'adguard_refresh': return [200, { ok: true, updated: 1 }];
    case 'adguard_rule': {
      const d = String(b.domain ?? '').toLowerCase().trim();
      if (!/^[a-z0-9.-]{1,253}$/.test(d)) return [200, { error: 'bad domain' }];
      agh.rules = agh.rules.filter((r) => r !== '||' + d + '^' && r !== '@@||' + d + '^');
      if (b.action === 'block') agh.rules.push('||' + d + '^'); else if (b.action === 'allow') agh.rules.push('@@||' + d + '^');
      return [200, { ok: true }];
    }
    case 'adguard_setup': case 'adguard_login': case 'adguard_dns': return [200, { ok: true }];

    case 'vpn': return [200, { installed: true, packages: ['wireguard-tools'], mode: 'router',
      profiles: vpns.map((v) => ({ ...v, devices: devices.filter((d) => d.vpn === v.id).length, connected: v.on, last_handshake: v.on ? now() - 40 : 0, down: v.on ? 48_200_000 : 0, up: v.on ? 3_100_000 : 0 })) }];
    case 'vpn_add': {
      const f = b.set ?? {};
      if (!/\[Interface\][\s\S]*PrivateKey[\s\S]*\[Peer\][\s\S]*Endpoint/i.test(f.conf ?? '')) return [200, { error: 'this doesn\'t look like a WireGuard file: it needs [Interface] and [Peer] with an Endpoint' }];
      const server = /Endpoint\s*=\s*([^:\s]+)/i.exec(f.conf)?.[1] ?? '';
      const full = /AllowedIPs\s*=.*0\.0\.0\.0\/0/i.test(f.conf);
      const id = 'dmvpn' + (vpns.length + 1);
      vpns.push({ id, name: String(f.name || 'VPN ' + (vpns.length + 1)).slice(0, 30), on: false, server, connected: false, last_handshake: 0, down: 0, up: 0, dns: '10.2.0.1', full, kill_switch: full && f.kill_switch !== false });
      return [200, { ok: true, id, confirm_within: 90 }];
    }
    case 'vpn_set': {
      const v = vpns.find((x) => x.id === b.id); const f = b.set ?? {};
      if (!v) return [200, { error: 'no such VPN profile' }];
      if ('name' in f) v.name = String(f.name).slice(0, 30);
      if ('on' in f) v.on = !!f.on;
      if ('kill_switch' in f) { if (f.kill_switch && !v.full) return [200, { error: 'this VPN only carries some addresses, so the other ones need the normal internet' }]; v.kill_switch = !!f.kill_switch; }
      return [200, { ok: true, confirm_within: 90 }];
    }
    case 'vpn_delete': {
      const i = vpns.findIndex((x) => x.id === b.id);
      if (i < 0) return [200, { error: 'no such VPN profile' }];
      for (const d of devices) if (d.vpn === b.id) { d.vpn = null; d.vpn_name = null; }
      vpns.splice(i, 1);
      return [200, { ok: true, confirm_within: 90 }];
    }
  }
  return null;
}

export const vpnName = (id: string) => vpns.find((v) => v.id === id)?.name ?? null;
