import { useEffect, useMemo, useRef } from 'preact/hooks';
import { Globe, WifiHigh, DotsThree, Plus, Minus, CornersOut } from '@phosphor-icons/react';
import type { Device, NetMap as MapData } from '../api';
import { deviceIcon, status } from '../devices';
import { rate } from '../format';
import { Logo } from '../ui/Logo';
import { build, applyRates, shapeKey, radius, bounds, type Item } from './layout';

// The live network map. Lines and circles are SVG; the moving dots on the
// lines (blue down, orange up, faster and more of them the busier a line is)
// are moved straight in the DOM each frame, outside Preact, so a busy network
// doesn't re-render the page 60 times a second.

type Rates = Record<string, { down: number; up: number }>;

const short = (s: string, n = 17) => (s.length > n ? s.slice(0, n - 1).trimEnd() + '…' : s);
const reduceMotion = () => matchMedia('(prefers-reduced-motion: reduce)').matches;

function hash(s: string) {
  let h = 0;
  for (let i = 0; i < s.length; i++) h = (h * 31 + s.charCodeAt(i)) | 0;
  return (h & 0xff) / 255;
}

export function NetMap({ devices, map, rates, up, routerName, interactive = false, onDevice, onMore, class: cls }: {
  devices: Device[]; map: MapData | null; rates: Rates; up: boolean; routerName: string;
  interactive?: boolean; onDevice?: (mac: string) => void; onMore?: () => void; class?: string;
}) {
  const box = useRef<HTMLDivElement>(null);
  const world = useRef<SVGGElement>(null);
  const dotLayer = useRef<SVGGElement>(null);
  const view = useRef({ ox: 0, oy: 0, s: 1, fitted: false, moved: false });

  const key = shapeKey(devices, map, up, routerName);
  const { items, hidden } = useMemo(() => build(devices, map, rates, up, routerName), [key]);
  const prevCount = useRef(0);
  applyRates(items, rates);
  const ref = useRef(items);
  ref.current = items;

  function paint() {
    const v = view.current;
    world.current?.setAttribute('transform', `translate(${v.ox} ${v.oy}) scale(${v.s})`);
  }

  function fit() {
    const el = box.current;
    if (!el || !items.length) return;
    const b = bounds(ref.current);
    const w = el.clientWidth, h = el.clientHeight;
    if (!w || !h) return;
    const s = Math.max(0.25, Math.min(interactive ? 1.4 : 1.15, w / b.w, h / b.h));
    view.current = { ox: w / 2 - (b.x0 + b.w / 2) * s, oy: h / 2 - (b.y0 + b.h / 2) * s, s, fitted: true, moved: false };
    paint();
  }

  // Fit on first draw, when the box changes size (unless moved by hand), and
  // when many devices came or went.
  useEffect(() => {
    if (!view.current.fitted || !view.current.moved || Math.abs(items.length - prevCount.current) > 3) fit();
    else paint();
    prevCount.current = items.length;
  }, [items]);

  useEffect(() => {
    const el = box.current!;
    const ro = new ResizeObserver(() => { if (!view.current.moved) fit(); });
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  // The moving dots.
  useEffect(() => {
    const layer = dotLayer.current!;
    const NS = 'http://www.w3.org/2000/svg';
    const pool: SVGCircleElement[] = [];
    const still = reduceMotion();
    let frame = 0;
    const draw = (ms: number) => {
      const now = ms / 1000;
      let used = 0;
      for (const it of ref.current) {
        const p = it.parent;
        if (!p || (it.kind === 'router' && !up)) continue;
        for (const down of [true, false]) {
          const bps = down ? it.down : it.up;
          if (bps < 2000) continue;
          const n = bps < 1e5 ? 1 : bps < 1e6 ? 2 : bps < 1e7 ? 3 : 4;
          const secs = Math.min(2.4, Math.max(0.55, 2.4 - 0.35 * Math.log10(bps / 1000)));
          const dx = it.x - p.x, dy = it.y - p.y, len = Math.hypot(dx, dy);
          if (len < 1) continue;
          const a = radius(p) / len, b = 1 - radius(it) / len;
          if (b <= a) continue;
          // Down and up side by side, not on top of each other.
          const side = down ? 3.5 : -3.5;
          const nx = (-dy / len) * side, ny = (dx / len) * side;
          const seed = hash(it.key);
          for (let i = 0; i < n; i++) {
            let t = still ? (i + 0.5) / n : (now / secs + i / n + seed) % 1;
            if (!down) t = 1 - t;
            const f = a + (b - a) * t;
            let c = pool[used];
            if (!c) {
              c = document.createElementNS(NS, 'circle');
              c.setAttribute('r', '3.6');
              layer.appendChild(c);
              pool.push(c);
            }
            c.setAttribute('cx', (p.x + dx * f + nx).toFixed(1));
            c.setAttribute('cy', (p.y + dy * f + ny).toFixed(1));
            c.setAttribute('class', down ? 'dot-down' : 'dot-up');
            c.style.display = '';
            used++;
          }
        }
      }
      for (let i = used; i < pool.length; i++) pool[i].style.display = 'none';
      frame = requestAnimationFrame(draw);
    };
    frame = requestAnimationFrame(draw);
    return () => { cancelAnimationFrame(frame); layer.replaceChildren(); };
  }, [up]);

  // Moving and zooming the full-page map: drag, wheel, pinch, double click.
  useEffect(() => {
    if (!interactive) return;
    const el = box.current!;
    const pts = new Map<number, { x: number; y: number }>();
    let dragged = false;
    const zoomAt = (x: number, y: number, k: number) => {
      const v = view.current;
      const s = Math.max(0.2, Math.min(3, v.s * k));
      v.ox = x - ((x - v.ox) * s) / v.s;
      v.oy = y - ((y - v.oy) * s) / v.s;
      v.s = s;
      v.moved = true;
      paint();
    };
    const local = (e: PointerEvent | WheelEvent | MouseEvent) => {
      const r = el.getBoundingClientRect();
      return { x: e.clientX - r.left, y: e.clientY - r.top };
    };
    const down = (e: PointerEvent) => {
      if ((e.target as Element).closest('button')) return;
      pts.set(e.pointerId, local(e));
      dragged = false;
    };
    const move = (e: PointerEvent) => {
      const last = pts.get(e.pointerId);
      if (!last) return;
      const now = local(e);
      if (pts.size === 1) {
        if (!dragged && Math.hypot(now.x - last.x, now.y - last.y) < 4) return;
        if (!dragged) el.setPointerCapture(e.pointerId);
        dragged = true;
        const v = view.current;
        v.ox += now.x - last.x; v.oy += now.y - last.y; v.moved = true;
        paint();
      } else if (pts.size === 2) {
        const [o] = [...pts.entries()].filter(([id]) => id !== e.pointerId);
        const before = Math.hypot(last.x - o[1].x, last.y - o[1].y);
        const after = Math.hypot(now.x - o[1].x, now.y - o[1].y);
        if (before > 0) zoomAt((now.x + o[1].x) / 2, (now.y + o[1].y) / 2, after / before);
        dragged = true;
      }
      pts.set(e.pointerId, now);
    };
    const up = (e: PointerEvent) => { pts.delete(e.pointerId); };
    const wheel = (e: WheelEvent) => {
      e.preventDefault();
      const p = local(e);
      zoomAt(p.x, p.y, Math.exp(-e.deltaY * (e.deltaMode === 1 ? 0.05 : 0.0018)));
    };
    const dbl = (e: MouseEvent) => { if (!(e.target as Element).closest('.nm-item, button')) fit(); };
    // A drag that ends on a device mustn't open it.
    const click = (e: MouseEvent) => { if (dragged) { e.stopPropagation(); e.preventDefault(); dragged = false; } };
    el.addEventListener('pointerdown', down);
    el.addEventListener('pointermove', move);
    el.addEventListener('pointerup', up);
    el.addEventListener('pointercancel', up);
    el.addEventListener('wheel', wheel, { passive: false });
    el.addEventListener('dblclick', dbl);
    el.addEventListener('click', click, true);
    return () => {
      el.removeEventListener('pointerdown', down);
      el.removeEventListener('pointermove', move);
      el.removeEventListener('pointerup', up);
      el.removeEventListener('pointercancel', up);
      el.removeEventListener('wheel', wheel);
      el.removeEventListener('dblclick', dbl);
      el.removeEventListener('click', click, true);
    };
  }, [interactive]);

  const activate = (it: Item) => {
    if (it.kind === 'device' && it.mac) onDevice?.(it.mac);
    else if (it.kind === 'more') onMore?.();
  };

  const zoomBtn = (k: number) => {
    const el = box.current!;
    const v = view.current;
    const s = Math.max(0.2, Math.min(3, v.s * k));
    const x = el.clientWidth / 2, y = el.clientHeight / 2;
    view.current = { ...v, ox: x - ((x - v.ox) * s) / v.s, oy: y - ((y - v.oy) * s) / v.s, s, moved: true };
    paint();
  };

  const router = items.find((i) => i.kind === 'router');
  const online = items.filter((i) => i.kind === 'device').length;

  return (
    <div class={'netmap' + (interactive ? ' interactive' : '') + (cls ? ' ' + cls : '')} ref={box}>
      <svg role="group" aria-label={`Network map: ${routerName}, ${online} devices online${router && (router.down || router.up) ? `, ${rate(router.down)} down, ${rate(router.up)} up` : ''}`}>
        <g ref={world}>
          {items.map((it) => it.parent && (
            <line x1={it.parent.x} y1={it.parent.y} x2={it.x} y2={it.y}
              class={'nm-line l-' + it.via + (it.via === 'internet' && !up ? ' broken' : '') + (it.node && !it.node.linked ? ' broken' : '')} />
          ))}
          <g ref={dotLayer} class="nm-dots" />
          {items.map((it) => <Node it={it} sub={interactive} onActivate={activate} />)}
        </g>
      </svg>
      {interactive && (
        <div class="nm-tools">
          <button class="icon-btn" aria-label="Zoom in" title="Zoom in" onClick={() => zoomBtn(1.25)}><Plus size={17} /></button>
          <button class="icon-btn" aria-label="Zoom out" title="Zoom out" onClick={() => zoomBtn(0.8)}><Minus size={17} /></button>
          <button class="icon-btn" aria-label="Fit to screen" title="Fit to screen" onClick={fit}><CornersOut size={17} /></button>
        </div>
      )}
      {hidden > 0 && <span class="sr">{hidden} quieter devices are grouped as “more”.</span>}
    </div>
  );
}

function Node({ it, sub, onActivate }: { it: Item; sub: boolean; onActivate: (it: Item) => void }) {
  const r = radius(it);
  const clickable = it.kind === 'device' || it.kind === 'more';
  const s = Math.round(r * 1.05);
  const I = it.kind === 'internet' ? Globe : it.kind === 'node' ? WifiHigh : it.kind === 'more' ? DotsThree : it.device ? deviceIcon(it.device) : null;
  const subText = it.kind === 'router'
    ? (it.down || it.up ? `↓ ${rate(it.down)}  ↑ ${rate(it.up)}` : '')
    : sub ? it.sub : '';
  const what = it.device ? `${it.label}, ${status(it.device).label}${it.sub ? ', ' + it.sub : ''}` : it.label;
  return (
    <g class={'nm-item k-' + it.kind + ' tone-' + it.tone} transform={`translate(${it.x.toFixed(1)} ${it.y.toFixed(1)})`}
      {...(clickable ? {
        role: 'button', tabIndex: 0, 'aria-label': it.kind === 'more' ? `${it.label}: show all devices` : `${what}. Open`,
        onClick: () => onActivate(it),
        onKeyDown: (e: KeyboardEvent) => { if (e.key === 'Enter' || e.key === ' ') { e.preventDefault(); onActivate(it); } },
      } : { 'aria-hidden': 'true' })}>
      <title>{what}</title>
      <circle r={r} class="nm-disc" />
      {it.kind === 'router'
        ? <g transform={`translate(${-r * 0.62} ${-r * 0.62})`}><Logo size={Math.round(r * 1.24)} /></g>
        : I && <g transform={`translate(${-s / 2} ${-s / 2})`} class="nm-icon"><I size={s} /></g>}
      <text y={r + 15} class="nm-label">{short(it.label)}</text>
      {subText && <text y={r + 28} class="nm-sub">{subText}</text>}
    </g>
  );
}
