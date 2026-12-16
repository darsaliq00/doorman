import { useMemo } from 'preact/hooks';
import { encode } from 'uqr';

/** A QR code as one SVG path (dark squares on a light quiet zone, in every theme). */
export function Qr({ text, size = 176, label }: { text: string; size?: number; label: string }) {
  const { d, n } = useMemo(() => {
    const qr = encode(text, { ecc: 'M', border: 2 });
    let path = '';
    qr.data.forEach((row, y) => row.forEach((on, x) => { if (on) path += `M${x} ${y}h1v1h-1z`; }));
    return { d: path, n: qr.size };
  }, [text]);
  return (
    <svg class="qr" width={size} height={size} viewBox={`0 0 ${n} ${n}`} role="img" aria-label={label} shape-rendering="crispEdges">
      <rect width={n} height={n} fill="#fff" />
      <path d={d} fill="#111" />
    </svg>
  );
}

/** The text phones read to join a WiFi network. */
export function wifiQr(ssid: string, key: string | null, encryption: string, hidden = false) {
  const esc = (s: string) => s.replace(/([\;,:"])/g, '\\$1');
  const open = !key || encryption === 'none';
  return `WIFI:T:${open ? 'nopass' : 'WPA'};S:${esc(ssid)};${open ? '' : `P:${esc(key!)};`}${hidden ? 'H:true;' : ''};`;
}
