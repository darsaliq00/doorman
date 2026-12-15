import { useState } from 'preact/hooks';
import type { Bucket } from '../api';
import { bytes } from '../format';

// Data used per hour or per day: download (blue) and upload (orange) side by
// side. Plain SVG; each bar names its value for screen readers and on hover.
export function UsageChart({ data, unit }: { data: Bucket[]; unit: 'hour' | 'day' }) {
  const [hover, setHover] = useState<number | null>(null);
  const W = 400, H = 140, top = 8, bottom = 20;
  const max = Math.max(1, ...data.map((b) => Math.max(b.down, b.up)));
  const step = W / data.length;
  const bw = Math.max(1.5, step * 0.34);
  const y = (v: number) => top + (H - top - bottom) * (1 - v / max);
  const when = (b: Bucket) => {
    const d = new Date(b.t * 1000);
    return unit === 'hour'
      ? d.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })
      : d.toLocaleDateString(undefined, { day: 'numeric', month: 'short' });
  };
  const every = unit === 'hour' ? 6 : 7;
  const sum = data.reduce((a, b) => ({ down: a.down + b.down, up: a.up + b.up }), { down: 0, up: 0 });
  const h = hover != null ? data[hover] : null;

  return (
    <figure class="chart">
      <figcaption class="chart-head">
        {h ? (
          <><span class="faint">{when(h)}</span><span><b class="down">{bytes(h.down)}</b> down</span><span><b class="up">{bytes(h.up)}</b> up</span></>
        ) : (
          <><span class="faint">{unit === 'hour' ? 'Last 24 hours' : 'Last 30 days'}</span><span><b class="down">{bytes(sum.down)}</b> down</span><span><b class="up">{bytes(sum.up)}</b> up</span></>
        )}
      </figcaption>
      <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="none" role="img"
        aria-label={`${unit === 'hour' ? 'Data per hour' : 'Data per day'}: ${bytes(sum.down)} down, ${bytes(sum.up)} up`}
        onPointerLeave={() => setHover(null)}>
        <line x1="0" x2={W} y1={H - bottom + 0.5} y2={H - bottom + 0.5} class="chart-axis" />
        {data.map((b, i) => {
          const x = i * step + (step - bw * 2 - 1) / 2;
          return (
            <g onPointerEnter={() => setHover(i)} class={hover === i ? 'on' : ''}>
              <rect x={i * step} y={0} width={step} height={H - bottom} class="chart-hit" />
              <rect x={x} y={y(b.down)} width={bw} height={Math.max(0, H - bottom - y(b.down))} rx="1" class="bar-down" />
              <rect x={x + bw + 1} y={y(b.up)} width={bw} height={Math.max(0, H - bottom - y(b.up))} rx="1" class="bar-up" />
              {i % every === 0 && <text x={i * step + step / 2} y={H - 5} class="chart-label">{when(b)}</text>}
            </g>
          );
        })}
      </svg>
    </figure>
  );
}
