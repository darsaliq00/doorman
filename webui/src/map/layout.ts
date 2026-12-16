// The network map's layout, ported from the phone app (NetMap.kt) so both
// draw the same picture: the internet on top, the router in the middle, its
// devices around it, and each mesh router's devices around that mesh router,
// facing away from the main router.
import { label, type Device, type NetMap, type MapNode } from '../api';

export type Kind = 'internet' | 'router' | 'node' | 'device' | 'more';
/** How an item hangs off its parent: decides the line's look. */
export type Via = 'internet' | 'wired' | 'wifi' | 'mesh' | 'meshdev' | 'unknown';

export type Item = {
  key: string;
  kind: Kind;
  label: string;
  sub: string;
  mac: string | null;
  parent: Item | null;
  via: Via;
  tone: 'accent' | 'ok' | 'wait' | 'bad' | 'muted' | 'node';
  device?: Device;
  node?: MapNode;
  children: Item[];
  x: number;
  y: number;
  down: number;
  up: number;
};

const BAND = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' } as const;

function item(p: Omit<Item, 'children' | 'x' | 'y' | 'down' | 'up'>): Item {
  return { ...p, children: [], x: 0, y: 0, down: 0, up: 0 };
}

export function build(devices: Device[], map: NetMap | null, rates: Record<string, { down: number; up: number }>, up: boolean, routerName: string) {
  const nodes = map?.nodes ?? [];
  const nodeOwn = new Set(nodes.flatMap((n) => [n.lan_mac, n.mac].filter(Boolean) as string[]));
  const nodeIps = new Set(nodes.map((n) => n.ip).filter(Boolean));
  const shown = devices.filter((d) => d.online && !nodeOwn.has(d.mac.toLowerCase()) && !nodeIps.has(d.ip));
  const rateOf = (mac: string) => { const r = rates[mac.toLowerCase()]; return r ? r.down + r.up : 0; };

  const internet = item({ key: 'internet', kind: 'internet', label: up ? 'Internet' : 'Internet down', sub: '', mac: null, parent: null, via: 'internet', tone: up ? 'ok' : 'bad' });
  const router = item({ key: 'router', kind: 'router', label: routerName, sub: '', mac: null, parent: internet, via: 'internet', tone: up ? 'accent' : 'bad' });
  internet.children.push(router);
  const all: Item[] = [internet, router];

  const nodeItems = new Map<string, Item>();
  for (const n of nodes) {
    nodeItems.set(n.mac, item({
      key: 'node' + n.mac, kind: 'node', label: n.name || 'Mesh router',
      sub: !n.linked ? 'Not linked' : n.signal != null ? `${n.signal} dBm` : 'Mesh',
      mac: n.mac, parent: router, via: 'mesh', tone: n.linked ? 'node' : 'bad', node: n,
    }));
  }

  const byParent = new Map<Item, Device[]>();
  for (const d of shown) {
    const l = map?.links[d.mac.toLowerCase()];
    const parent = l?.via === 'mesh' && l.node && nodeItems.get(l.node) ? nodeItems.get(l.node)! : router;
    if (!byParent.has(parent)) byParent.set(parent, []);
    byParent.get(parent)!.push(d);
  }

  let hidden = 0;
  for (const [parent, list] of byParent) {
    // Busy first; a very full router gets a "+N more".
    const sorted = [...list].sort((a, b) => rateOf(b.mac) - rateOf(a.mac) || label(a).toLowerCase().localeCompare(label(b).toLowerCase()));
    const cap = parent === router ? 30 : 16;
    const keep = sorted.length > cap ? sorted.slice(0, cap - 1) : sorted;
    for (const d of keep) {
      const l = map?.links[d.mac.toLowerCase()];
      const via: Via = l?.via === 'wired' ? 'wired' : l?.via === 'wifi' ? 'wifi' : l?.via === 'mesh' ? 'meshdev' : 'unknown';
      const sub = !l ? ''
        : l.via === 'wired' ? (l.port ? 'Cable, ' + l.port.toUpperCase().replace(/^LAN/, 'LAN ') : 'Cable')
        : l.via === 'wifi' ? [l.band ? BAND[l.band] : 'WiFi', l.signal != null ? `${l.signal} dBm` : ''].filter(Boolean).join(', ')
        : '';
      const tone = d.state === 'pending' ? 'wait' : d.state === 'blocked' ? 'bad' : d.paused || d.paused_now ? 'muted' : 'ok';
      const it = item({ key: 'dev' + d.mac, kind: 'device', label: label(d), sub, mac: d.mac.toLowerCase(), parent, via, tone, device: d });
      parent.children.push(it);
      all.push(it);
    }
    if (sorted.length > keep.length) {
      hidden += sorted.length - keep.length;
      const more = item({ key: 'more' + parent.key, kind: 'more', label: `+${sorted.length - keep.length} more`, sub: '', mac: null, parent, via: parent === router ? 'unknown' : 'meshdev', tone: 'muted' });
      parent.children.push(more);
      all.push(more);
    }
  }

  // Mesh routers sit spread out between the router's own devices.
  const merged = [...router.children];
  const nodeList = [...nodeItems.values()];
  nodeList.forEach((n, k) => {
    const at = Math.floor(((k + 0.5) * (merged.length - k + 1)) / nodeList.length) + k;
    merged.splice(Math.max(0, Math.min(merged.length, at)), 0, n);
  });
  router.children = merged;
  all.push(...nodeList);

  layout(internet, router);
  return { items: all, hidden };
}

/** Live speeds onto the items: each line carries what flows through it. */
export function applyRates(items: Item[], rates: Record<string, { down: number; up: number }>) {
  for (const it of items) { it.down = 0; it.up = 0; }
  for (const it of items) {
    if (it.kind !== 'device' || !it.mac) continue;
    const r = rates[it.mac];
    if (!r) continue;
    it.down = r.down; it.up = r.up;
    for (let p = it.parent; p && p.kind !== 'internet'; p = p.parent) { p.down += r.down; p.up += r.up; }
  }
}

/** Changes only when what's drawn changes (not with speeds), so the map doesn't jump. */
export function shapeKey(devices: Device[], map: NetMap | null, up: boolean, routerName: string) {
  const l = map?.links ?? {};
  return [up, routerName, ...(map?.nodes ?? []).map((n) => n.mac + n.name + n.linked),
    ...devices.filter((d) => d.online).map((d) => d.mac + label(d) + d.state + d.paused + d.paused_now + JSON.stringify(l[d.mac.toLowerCase()] ?? null)).sort()].join('|');
}

const weight = (it: Item) => (it.kind === 'node' ? Math.max(3, 1.5 + it.children.length * 0.7) : 1);

function layout(internet: Item, router: Item) {
  router.x = 0; router.y = 0;
  internet.x = 0; internet.y = -120;
  const kids = router.children;
  if (!kids.length) return;
  const total = kids.reduce((a, k) => a + weight(k), 0);
  const from = 35, span = 290;                       // degrees, 0 = straight up, clockwise
  const r1 = Math.max(130, (72 * total) / ((span * Math.PI) / 180));
  let acc = 0;
  for (const k of kids) {
    const w = weight(k);
    const a = ((from + (span * (acc + w / 2)) / total) * Math.PI) / 180;
    acc += w;
    const r = k.kind === 'node' ? r1 + 110 : r1;
    k.x = r * Math.sin(a); k.y = -r * Math.cos(a);
    if (k.kind === 'node' && k.children.length) {
      const n = k.children.length, arc = 220;
      const rc = Math.max(95, (70 * n) / ((arc * Math.PI) / 180));
      const start = (a * 180) / Math.PI - arc / 2;
      k.children.forEach((d, i) => {
        const b = ((start + (arc * (i + 0.5)) / n) * Math.PI) / 180;
        d.x = k.x + rc * Math.sin(b); d.y = k.y - rc * Math.cos(b);
      });
    }
  }
}

export const radius = (it: Item) => (it.kind === 'router' ? 28 : it.kind === 'internet' || it.kind === 'node' ? 24 : 19);

export function bounds(items: Item[]) {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const it of items) {
    x0 = Math.min(x0, it.x - 60); y0 = Math.min(y0, it.y - 32);
    x1 = Math.max(x1, it.x + 60); y1 = Math.max(y1, it.y + 54);
  }
  return { x0, y0, x1, y1, w: x1 - x0, h: y1 - y0 };
}
