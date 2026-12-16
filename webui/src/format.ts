export function duration(sec: number) {
  sec = Math.max(0, Math.floor(sec));
  const d = Math.floor(sec / 86400), h = Math.floor((sec % 86400) / 3600), m = Math.floor((sec % 3600) / 60);
  if (d > 0) return `${d} d ${h} h`;
  if (h > 0) return `${h} h ${m} min`;
  return `${m} min`;
}

export function ago(ts: number, now = Date.now() / 1000) {
  const s = now - ts;
  if (s < 90) return 'just now';
  if (s < 3600) return `${Math.round(s / 60)} min ago`;
  if (s < 86400) return `${Math.round(s / 3600)} h ago`;
  return `${Math.round(s / 86400)} d ago`;
}

export function bytes(n: number) {
  const u = ['B', 'KB', 'MB', 'GB', 'TB'];
  let i = 0;
  while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
  return `${n < 10 && i > 0 ? n.toFixed(1) : Math.round(n)} ${u[i]}`;
}

/** Bits per second as "12.4 Mbit/s". */
export function rate(bps: number) {
  if (bps < 1000) return `${Math.round(bps)} bit/s`;
  if (bps < 1e6) return `${Math.round(bps / 1000)} kbit/s`;
  if (bps < 1e9) return `${(bps / 1e6).toFixed(bps < 1e7 ? 1 : 0)} Mbit/s`;
  return `${(bps / 1e9).toFixed(2)} Gbit/s`;
}

export function dateTime(ts: number) {
  return new Date(ts * 1000).toLocaleString(undefined, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit' });
}

export const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/** "1234567" style day sets as words: "Every day", "Mon to Fri", "Sat, Sun". */
export function days(set: string) {
  const s = [...new Set(set.split(''))].filter((c) => /[1-7]/.test(c)).sort().join('');
  if (s === '1234567') return 'Every day';
  if (s === '12345') return 'Mon to Fri';
  if (s === '67') return 'Sat and Sun';
  return s.split('').map((c) => DAYS[+c - 1]).join(', ');
}
