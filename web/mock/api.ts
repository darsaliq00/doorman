// A pretend router for `npm run dev`: answers /cgi-bin/doorman like the real
// API does (router/doorman/api), with sample devices, so the web app can be
// built and checked without a router. Only used by the dev server.
//
// Sign in with the password "doorman", or the key "demo-admin" / "demo-viewer".
import type { Plugin } from 'vite';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { randomBytes } from 'node:crypto';

type Who = { id: string; name: string; role: 'owner' | 'admin' | 'viewer' };

const ROUTER = 'Home router';
const PEOPLE: Record<string, Who> = {
  'demo-admin': { id: 'u_1a2b', name: 'Ayesha', role: 'admin' },
  'demo-viewer': { id: 'u_3c4d', name: 'Kabir', role: 'viewer' },
};
const OWNER: Who = { id: 'owner', name: 'Owner', role: 'owner' };
const sessions = new Map<string, Who>();
let fails = { n: 0, t: 0 };
const started = Date.now() / 1000 - 3 * 86400 - 7 * 3600 - 1260;

const now = () => Math.floor(Date.now() / 1000);

// Sample devices. Made up for development.
const devices = [
  ['a4:83:e7:1c:22:90', 'Living room TV', 'LGwebOSTV', 'approved', '192.168.1.24', true],
  ['f0:18:98:4b:7e:13', 'Work laptop', 'MacBook-Pro', 'approved', '192.168.1.31', true],
  ['3c:22:fb:91:0d:5e', 'Pixel 8', 'Pixel-8', 'approved', '192.168.1.45', true],
  ['b8:27:eb:6a:f1:02', '', 'raspberrypi', 'approved', '192.168.1.60', true],
  ['dc:a6:32:08:4c:aa', '', 'ESP_4CAA', 'waiting', '192.168.1.77', true],
  ['00:1a:79:5d:3e:c1', 'Office printer', 'HP-LaserJet', 'approved', '192.168.1.90', false],
  ['70:3a:cb:12:9f:44', 'Guest phone', 'iPhone', 'blocked', '192.168.1.112', false],
].map(([mac, name, hostname, state, ip, online]) => ({
  mac, name, hostname, state, ip, online,
  last_seen: now() - (online ? 5 : 7200), first_seen: started,
}));

function send(res: ServerResponse, status: number, body: unknown, cookie?: string) {
  res.statusCode = status;
  res.setHeader('Content-Type', 'application/json');
  res.setHeader('Cache-Control', 'no-store');
  if (cookie) res.setHeader('Set-Cookie', cookie);
  res.end(JSON.stringify(body));
}

function readBody(req: IncomingMessage): Promise<any> {
  return new Promise((resolve) => {
    let raw = '';
    req.on('data', (c: Buffer) => (raw += c));
    req.on('end', () => { try { resolve(raw ? JSON.parse(raw) : {}); } catch { resolve(null); } });
  });
}

function sessionOf(req: IncomingMessage): Who | null {
  const m = /(?:^|;)\s*dm_s=([0-9a-f]{64})/.exec(req.headers.cookie ?? '');
  return m ? sessions.get(m[1]) ?? null : null;
}

// Same rule as router/doorman/web.uc: JSON body, and Origin (when sent) is this host.
function sameOrigin(req: IncomingMessage) {
  if (!/^application\/json/.test(req.headers['content-type'] ?? '')) return false;
  const origin = req.headers.origin;
  if (!origin) return true;
  const host = req.headers.host ?? '';
  return origin === `http://${host}` || origin === `https://${host}`;
}

const cookie = (sid: string, age: number) => `dm_s=${sid}; Path=/; Max-Age=${age}; HttpOnly; SameSite=Strict`;

async function handle(req: IncomingMessage, res: ServerResponse) {
  const url = new URL(req.url ?? '/', 'http://x');
  const a = url.searchParams.get('a') ?? 'list';
  const post = req.method === 'POST';
  // Slow enough to see loading states.
  await new Promise((r) => setTimeout(r, 250 + Math.random() * 250));

  if (a === 'web_hello') return send(res, 200, { router: ROUTER, signed_in: !!sessionOf(req) });
  if (post && !sameOrigin(req)) return send(res, 403, { error: 'this request did not come from the Doorman web app' });

  if (a === 'web_login') {
    if (!post) return send(res, 405, { error: 'use POST' });
    const wait = 300 - (now() - fails.t);
    if (fails.n >= 5 && wait > 0) return send(res, 429, { error: `Too many tries. Try again in ${Math.ceil(wait / 60)} minutes.`, wait });
    const b = await readBody(req);
    if (!b || typeof b !== 'object') return send(res, 400, { error: 'send a password or a key' });
    const key = String(b.key ?? '').trim().replace(/^.*[?&]t=/, '').replace(/&.*$/, '');
    const who = b.password != null ? (b.password === 'doorman' ? OWNER : null) : PEOPLE[key] ?? null;
    if (!who) {
      fails = now() - fails.t >= 300 ? { n: 1, t: now() } : { n: fails.n + 1, t: now() };
      return send(res, 401, { error: b.password != null ? 'That password is not right.' : 'That key is not valid on this router.' });
    }
    fails = { n: 0, t: 0 };
    const sid = randomBytes(32).toString('hex');
    sessions.set(sid, who);
    return send(res, 200, { ok: true, ...who, router: ROUTER }, cookie(sid, 7 * 86400));
  }
  if (a === 'web_logout') return send(res, 200, { ok: true }, cookie('', 0));

  const who = sessionOf(req);
  if (!who) return send(res, 401, { error: 'sign in first' });

  switch (a) {
    case 'whoami': return send(res, 200, { ...who, router: ROUTER });
    case 'info': return send(res, 200, {
      model: 'Cudy WR3000 v1', hostname: 'OpenWrt', firmware: 'OpenWrt 24.10.2 r28739-d9340319c6',
      version: '24.10.2', target: 'mediatek/filogic', kernel: '6.6.93',
      uptime: Math.floor(Date.now() / 1000 - started), load: [0.18, 0.22, 0.19],
      memory: { total: 256 * 1048576, available: 151 * 1048576 }, temperature: 51.4,
      wan: { interface: 'wan', proto: 'pppoe', up: true, uptime: 86400 * 3, ip: '100.71.18.204', gateway: '100.64.0.1', device: 'pppoe-wan', dns: ['1.1.1.1'] },
      lan_ip: '192.168.1.1', tailscale_ip: '100.88.14.3', pending_change: null, lights_on: true, time: now(),
    });
    case 'list': return send(res, 200, { enforce: true, wifi_block: false, seq: 1, devices });
    case 'approve':
    case 'block': {
      if (!post) return send(res, 405, { error: 'use POST' });
      if (who.role === 'viewer') return send(res, 403, { error: 'view only: ask the owner to make this change' });
      const b = await readBody(req);
      const d = devices.find((x) => x.mac === b?.mac);
      if (!d) return send(res, 400, { error: 'no such device' });
      d.state = a === 'approve' ? 'approved' : 'blocked';
      return send(res, 200, { ok: true });
    }
    default: return send(res, 400, { error: 'unknown action' });
  }
}

export function mockApi(): Plugin {
  return {
    name: 'doorman-mock-api',
    // The dev server, and `vite preview` (the built app, with its security policy).
    configureServer(server) {
      server.middlewares.use('/cgi-bin/doorman', (req, res) => { void handle(req, res); });
    },
    configurePreviewServer(server) {
      server.middlewares.use('/cgi-bin/doorman', (req, res) => { void handle(req, res); });
    },
  };
}
