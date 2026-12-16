// The pretend router's Router and People side: people, activity log,
// schedules, firmware, lights, backup. Made up for development; shapes match
// router/doorman/system.uc, users.uc, audit.uc and sched.uc.

type Who = { id: string; name: string; role: 'owner' | 'admin' | 'viewer' };
type Reply = [number, unknown];

const now = () => Math.floor(Date.now() / 1000);
const hex = (n: number) => Array.from({ length: n }, () => Math.floor(Math.random() * 16).toString(16)).join('');

export const people: { id: string; name: string; role: string; created?: number; token?: string }[] = [
  { id: 'owner', name: 'Owner', role: 'owner' },
  { id: 'u_1a2b3c4d', name: 'Ayesha', role: 'admin', created: now() - 40 * 86400 },
  { id: 'u_5e6f7a8b', name: 'Kabir', role: 'viewer', created: now() - 12 * 86400 },
];

let logId = 9;
const log: any[] = [
  { id: 9, time: now() - 600, who: 'Ayesha', role: 'admin', action: 'wifi_set', text: 'changed WiFi “Mehta Home 5G”: password', undone: false, can_undo: true },
  { id: 8, time: now() - 3 * 3600, who: 'Owner', role: 'owner', action: 'approve', text: 'approved Pixel 8', undone: false, can_undo: false },
  { id: 7, time: now() - 26 * 3600, who: 'Ayesha', role: 'admin', action: 'device_set', text: 'set bedtime for Pixel 8: 23:00 to 07:00', undone: false, can_undo: true },
  { id: 6, time: now() - 3 * 86400, who: 'Owner', role: 'owner', action: 'user_add', text: 'added Kabir (viewer)', undone: false, can_undo: false },
  { id: 5, time: now() - 4 * 86400, who: 'Owner', role: 'owner', action: 'sqm_set', text: 'turned SQM on: 27 Mbit/s down, 27 Mbit/s up', undone: false, can_undo: false },
];
const record = (who: Who, action: string, text: string) => log.unshift({ id: ++logId, time: now(), who: who.name, role: who.role, action, text, undone: false, can_undo: false });

const ACTIONS = { reboot: 'Restart the router', wifi_off: 'Turn WiFi off', wifi_on: 'Turn WiFi on', guest_on: 'Turn guest WiFi on', guest_off: 'Turn guest WiFi off', bloat_test: 'Run the lag test', game_on: 'Game mode on', game_off: 'Game mode off' } as Record<string, string>;
const schedules = [{ id: 's_9f3a01c2', action: 'reboot', time: '04:30', days: '7', enabled: true }];
let lightsOn = true;
let upgrading = 0;

const OWNER_ONLY = ['users', 'user_add', 'user_del'];

export async function systemAction(a: string, post: boolean, who: Who, body: () => Promise<any>): Promise<Reply | null> {
  const known = ['users', 'user_add', 'user_del', 'log', 'undo', 'reboot', 'lights', 'luci_session', 'firmware', 'firmware_upgrade', 'firmware_log',
    'backup', 'restore', 'schedules', 'schedule_add', 'schedule_del', 'schedule_set'];
  if (!known.includes(a)) return null;
  const isPost = !['users', 'log', 'firmware', 'firmware_log', 'schedules'].includes(a);
  if (isPost !== post) return [405, { error: isPost ? 'use POST' : 'use GET' }];
  if (OWNER_ONLY.includes(a) && who.role !== 'owner') return [403, { error: 'only the owner can do this' }];
  if (post && who.role === 'viewer') return [403, { error: 'view only: ask the owner to make this change' }];
  const b = post ? await body() : {};

  switch (a) {
    case 'users': return [200, { users: people.map(({ token, ...p }) => p) }];
    case 'user_add': {
      const name = String(b.name ?? '').trim();
      if (!name || name.length > 40) return [200, { error: 'give a name (up to 40 characters)' }];
      if (!['admin', 'viewer'].includes(b.role)) return [200, { error: 'role must be admin or viewer' }];
      const p = { id: 'u_' + hex(8), name, role: b.role, created: now(), token: hex(48) };
      people.push(p);
      record(who, a, `added ${name} (${b.role})`);
      return [200, { ok: true, id: p.id, name, role: p.role, token: p.token, pair_url: `doorman://pair?u=http%3A%2F%2F100.88.14.3%3A8099&t=${p.token}&n=Home%20router` }];
    }
    case 'user_del': {
      const i = people.findIndex((p) => p.id === b.id && p.id !== 'owner');
      if (i < 0) return [200, { error: 'no such person' }];
      const [p] = people.splice(i, 1);
      record(who, a, `removed ${p.name}`);
      return [200, { ok: true, name: p.name }];
    }
    case 'log': return [200, { entries: log.slice(0, 100) }];
    case 'undo': {
      const e = log.find((x) => x.id === +b.id);
      if (!e) return [200, { error: 'no such entry' }];
      if (!e.can_undo || e.undone) return [200, { error: 'this change can\'t be undone any more (something changed since)' }];
      e.undone = true; e.can_undo = false;
      record(who, 'undo', 'undid: ' + e.text);
      return [200, { ok: true, confirm_within: 90 }];
    }
    case 'reboot': record(who, a, 'restarted the router'); return [200, { ok: true }];
    case 'lights': lightsOn = !!b.on; return [200, { ok: true }];
    case 'luci_session': return [200, { ok: true, sid: hex(32), cookie: 'sysauth_http' }];
    case 'firmware':
      await new Promise((r) => setTimeout(r, 2500));
      return [200, {
        available: true, current: '24.10.2', latest: '24.10.4', up_to_date: false, blocked: null, kept_count: 14,
        kept: ['adguardhome', 'tailscale', 'sqm-scripts', 'nlbwmon', 'luci', 'luci-app-sqm', 'curl'],
        outside: [{ name: 'doorman', reinstall: true }, { name: 'luci-theme-argon', reinstall: true }], last_reinstall: null, details: '',
      }];
    case 'firmware_upgrade': upgrading = now(); record(who, a, 'started a firmware upgrade'); return [200, { ok: true, reinstall: ['doorman', 'luci-theme-argon'] }];
    case 'firmware_log': {
      const t = now() - upgrading;
      const lines = ['Requesting a build of OpenWrt 24.10.4 for mediatek/filogic...', 'Build queued, position 2', 'Building...', 'Downloading firmware image', 'Verifying image', 'Installing: the router restarts now'];
      return [200, { log: upgrading ? lines.slice(0, Math.min(lines.length, 1 + Math.floor(t / 4))).join('\n') : '' }];
    }
    case 'backup': return [200, { ok: true, name: `backup-OpenWrt-${new Date().toISOString().slice(0, 10)}.tar.gz`, b64: Buffer.from('pretend backup file\n').toString('base64') }];
    case 'restore':
      if (!b.b64 || Buffer.from(b.b64, 'base64').length < 100) return [200, { error: 'empty backup' }];
      return [200, { error: 'not a valid backup file' }];
    case 'schedules': return [200, { schedules: schedules.map((s) => ({ ...s, title: ACTIONS[s.action] })), actions: ACTIONS }];
    case 'schedule_add': {
      if (!ACTIONS[b.action]) return [200, { error: 'unknown action' }];
      if (!/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(b.time ?? '')) return [200, { error: 'time must be HH:MM' }];
      const days = String(b.days ?? '1234567').replace(/[^1-7]/g, '');
      if (!days) return [200, { error: 'pick at least one day' }];
      schedules.push({ id: 's_' + hex(8), action: b.action, time: b.time, days, enabled: true });
      schedules.sort((x, y) => (x.time < y.time ? -1 : 1));
      return [200, { ok: true }];
    }
    case 'schedule_del': { const i = schedules.findIndex((s) => s.id === b.id); if (i >= 0) schedules.splice(i, 1); return [200, { ok: true }]; }
    case 'schedule_set': { const s = schedules.find((x) => x.id === b.id); if (s) s.enabled = !!b.enabled; return [200, { ok: true }]; }
  }
  return null;
}

export const lights = () => lightsOn;
