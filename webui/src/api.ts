// Talks to the router's Doorman API (router/doorman/api) at /cgi-bin/doorman,
// on the same web server as this page. The browser signs in once and the
// router keeps a session cookie (HttpOnly), so no key is kept in the page.

const BASE = '/cgi-bin/doorman';

export class ApiError extends Error {
  constructor(message: string, readonly status: number, readonly data: any = null) {
    super(message);
  }
}

/** Called when the router says the session is gone (signed out elsewhere, removed, expired). */
let onSignedOut: () => void = () => {};
export function whenSignedOut(fn: () => void) { onSignedOut = fn; }

/** The router's messages are lower-case phrases ("bad channel"): make them sentences. */
const sentence = (m: string) => {
  const t = String(m).trim();
  return t ? t[0].toUpperCase() + t.slice(1) + (/[.!?]$/.test(t) ? '' : '.') : t;
};

async function call<T>(method: 'GET' | 'POST', action: string, query: Record<string, string> = {}, body?: unknown): Promise<T> {
  const qs = new URLSearchParams({ a: action, ...query });
  let res: Response;
  try {
    res = await fetch(`${BASE}?${qs}`, {
      method,
      credentials: 'same-origin',
      headers: body === undefined ? {} : { 'Content-Type': 'application/json' },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
  } catch {
    throw new ApiError('Can’t reach the router. Check that this computer is on the home network.', 0);
  }
  let data: any = null;
  try { data = await res.json(); } catch { /* not JSON: an old Doorman or another page */ }
  if (res.status === 401 && action !== 'web_login') onSignedOut();
  if (!res.ok || data?.error) {
    const msg = data?.error ?? (res.status === 404 ? 'This router’s Doorman is too old for the web app. Update it from the phone app.' : `The router answered ${res.status}.`);
    throw new ApiError(sentence(msg), res.status, data);
  }
  return data as T;
}

export const get = <T>(action: string, query?: Record<string, string>) => call<T>('GET', action, query);
export const post = <T>(action: string, body: unknown = {}, query?: Record<string, string>) => call<T>('POST', action, query, body);

export type Role = 'owner' | 'admin' | 'viewer';
export type Me = { id: string; name: string; role: Role; router: string };

export type Hello = { router: string; signed_in: boolean };

export type Info = {
  model: string; hostname: string; firmware: string; version: string; target: string; kernel: string;
  uptime: number; load: number[]; memory: { total: number; available: number }; temperature: number | null;
  wan: { up: boolean; interface?: string; proto?: string; ip?: string; gateway?: string; uptime?: number };
  lan_ip: string; tailscale_ip: string; lights_on: boolean; time: number;
  /** A change waiting for confirmation: the router undoes it at revert_at unless kept. */
  pending_change?: { revert_at: number } | null;
};

export type Schedule = { from: string; to: string; days: string };
export type Limit = { mb: number; action: 'alert' | 'pause' };

export type Device = {
  mac: string; name: string; hostname: string; state: 'approved' | 'pending' | 'blocked';
  ip: string; online: boolean; last_seen: number; first_seen: number;
  paused: boolean; paused_now: boolean; schedule: Schedule | null;
  limit: Limit | null; day_limit: Limit | null; vpn: string | null; vpn_name: string | null;
};
export type DeviceList = { enforce: boolean; wifi_block: boolean; seq: number; devices: Device[] };

/** Live speeds in bits per second, by MAC. Empty on the first call (needs two samples). */
export type Speed = { interval: number; bps: Record<string, { down: number; up: number }> };

export type MapLink = { via: 'wired' | 'wifi' | 'mesh' | string; band?: '2g' | '5g' | '6g' | null; port?: string | null; node?: string; signal?: number };
export type MapNode = { mac: string; name: string; ip: string; linked: boolean; signal?: number | null; lan_mac: string | null };
export type NetMap = { links: Record<string, MapLink>; nodes: MapNode[] };

export type Bucket = { t: number; down: number; up: number };
export type History = {
  available: boolean; small?: boolean; hours?: Bucket[]; days?: Bucket[]; since?: string | null;
  sites: { allowed: boolean; on?: boolean; today?: { name: string; down: number; up: number }[]; week?: { name: string; down: number; up: number }[] };
};

export type Band = '2g' | '5g' | '6g';
export type Radio = { id: string; band: Band; channel: string; live_channel?: number; htmode: string; txpower: string; country: string; enabled: boolean; up: boolean };
export type WifiClient = { mac: string; signal: number; rx_rate?: number; tx_rate?: number; inactive?: number };
export type WifiNet = {
  id: string; ssid: string; radio: string; network: string; encryption: string; key: string | null;
  hidden: boolean; enabled: boolean; isolate: boolean; guest: boolean; ifname: string; clients: WifiClient[];
};
export type WifiData = {
  radios: Radio[]; networks: WifiNet[];
  guest: { exists: boolean; enabled: boolean; subnet: string; networks: WifiNet[]; off_at: number };
};

export type Wan = {
  proto: string; disabled?: boolean; username?: string; has_password?: boolean; ipaddr?: string; netmask?: string;
  gateway?: string; dns?: string | string[]; device?: string; up: boolean; uptime?: number; address?: string; via?: string; pppoe_ok?: boolean;
};
export type Internet = {
  how: 'wan' | 'wifi' | 'ap'; online: boolean;
  mode: { mode: 'router' | 'ap' | string };
  wifi: { on: boolean; ssid?: string | null; up?: boolean; address?: string; gateway?: string };
  wan: Wan | null;
};
export type Failover = {
  supported: boolean; on: boolean; active: 'main' | 'backup' | null | string; since: number;
  main: { up: boolean; ok: boolean; address?: string } | null;
  backup: { device?: string; up: boolean; ok: boolean; address?: string } | null;
  candidates: { device: string; kind: string; link: boolean }[]; vlan: boolean;
};
export type Sqm = {
  installed: boolean; configured?: boolean; enabled?: boolean; interface?: string; interface_ok?: boolean;
  running?: boolean; download?: number; upload?: number; qdisc?: string; script?: string;
};
export type Grade = 'A+' | 'A' | 'B' | 'C' | 'D' | 'F' | string;
export type BloatSide = { ms: number; max_ms: number; increase_ms: number; grade: Grade; bps: number | null } | null;
export type Bloat = {
  none?: boolean; time?: number; idle_ms?: number; down?: BloatSide; up?: BloatSide; grade?: Grade;
  upload_needs?: string | null; sqm: Sqm; suggest?: { download: number; upload: number; why: string } | null;
  autorate_tip?: string | null; note?: string | null;
};
export type SpeedTest = { down_bps: number | null; up_bps: number | null; upload_needs: string | null; ping_ms: number | null; loss: number | null; time: number };

export const label = (d: Device) => d.name || d.hostname || 'Unnamed device';
