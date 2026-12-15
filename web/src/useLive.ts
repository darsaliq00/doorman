import { useEffect, useState, useCallback } from 'preact/hooks';

/**
 * Loads something from the router, then again every `every` ms while the tab
 * is visible (a hidden tab asks nothing, so the router's few web server slots
 * stay free for LuCI and the phone app).
 */
export function useLive<T>(load: () => Promise<T>, every = 5000) {
  const [data, setData] = useState<T | null>(null);
  const [error, setError] = useState<string | null>(null);

  const refresh = useCallback(async () => {
    try {
      setData(await load());
      setError(null);
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e));
    }
  }, [load]);

  useEffect(() => {
    let timer = 0;
    let stopped = false;
    const tick = async () => {
      if (document.visibilityState === 'visible') await refresh();
      if (!stopped) timer = window.setTimeout(tick, every);
    };
    const onShow = () => {
      if (document.visibilityState === 'visible') { clearTimeout(timer); void tick(); }
    };
    void tick();
    document.addEventListener('visibilitychange', onShow);
    return () => {
      stopped = true;
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', onShow);
    };
  }, [refresh, every]);

  return { data, error, refresh, setData };
}
