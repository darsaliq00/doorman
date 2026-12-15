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
    throw new ApiError(msg, res.status, data);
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

export const label = (d: Device) => d.name || d.hostname || 'Unnamed device';
