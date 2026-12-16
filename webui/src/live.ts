import { signal, type Signal } from '@preact/signals';
import { useEffect } from 'preact/hooks';

// Data several parts of a page show at once (the device list, live speeds,
// the network map) is loaded once and shared: one request per interval, only
// while something on screen uses it and the tab is visible. The router's main
// web server has few slots and LuCI shares them.

type Entry<T> = {
  data: Signal<T | null>;
  error: Signal<string | null>;
  users: number;
  every: number;
  timer: number;
  busy: boolean;
  load: () => Promise<T>;
};

const entries = new Map<string, Entry<any>>();

async function run<T>(e: Entry<T>) {
  if (e.busy) return;
  e.busy = true;
  try {
    e.data.value = await e.load();
    e.error.value = null;
  } catch (err) {
    e.error.value = err instanceof Error ? err.message : String(err);
  } finally {
    e.busy = false;
  }
}

function schedule(e: Entry<any>) {
  clearTimeout(e.timer);
  if (e.users <= 0) return;
  e.timer = window.setTimeout(async () => {
    if (document.visibilityState === 'visible') await run(e);
    schedule(e);
  }, e.every);
}

document.addEventListener('visibilitychange', () => {
  if (document.visibilityState !== 'visible') return;
  for (const e of entries.values()) if (e.users > 0) { void run(e); schedule(e); }
});

function entry<T>(key: string, load: () => Promise<T>, every: number): Entry<T> {
  let e = entries.get(key) as Entry<T> | undefined;
  if (!e) {
    e = { data: signal(null), error: signal(null), users: 0, every, timer: 0, busy: false, load };
    entries.set(key, e);
  }
  e.every = Math.min(e.every, every);
  return e;
}

/** Shared live data: `key` names it, the fastest `every` asked for wins. */
export function useShared<T>(key: string, load: () => Promise<T>, every: number) {
  const e = entry(key, load, every);
  useEffect(() => {
    e.users++;
    if (e.users === 1 || e.data.value == null) void run(e);
    schedule(e);
    return () => { e.users--; if (e.users <= 0) clearTimeout(e.timer); };
  }, [key]);
  return { data: e.data.value, error: e.error.value, refresh: () => run(e) };
}

/** Load again now (after a change), wherever it's shown. */
export function refreshShared(key: string) {
  const e = entries.get(key);
  if (e) return run(e);
}

/** Forget everything (on sign-out). */
export function clearShared() {
  for (const e of entries.values()) { clearTimeout(e.timer); e.data.value = null; e.error.value = null; }
}
