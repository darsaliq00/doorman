import { useEffect, useState } from 'preact/hooks';
import { CircleNotch, ClockCounterClockwise } from '@phosphor-icons/react';
import { applying, keepChange } from '../change';
import { useInfo } from '../devices';
import { canChange } from '../state';
import { showToast } from './toast';
import { ApiError } from '../api';

function useNow(on: boolean) {
  const [, tick] = useState(0);
  useEffect(() => {
    if (!on) return;
    const t = setInterval(() => tick((n) => n + 1), 1000);
    return () => clearInterval(t);
  }, [on]);
  return Date.now();
}

// The bar under the top bar while a change is applied, and when a change made
// somewhere else still waits to be kept (the router undoes it otherwise).
export function ChangeBar() {
  const info = useInfo();
  const a = applying.value;
  const pending = info.data?.pending_change;
  const now = useNow(!!a || !!pending);
  const [busy, setBusy] = useState(false);

  if (a) {
    const left = a.until ? Math.max(0, Math.round((a.until - now) / 1000)) : 0;
    return (
      <div class="change-bar" role="status">
        <CircleNotch size={16} class="spin" />
        <span>
          {a.phase === 'saving' ? `Saving ${a.what}…`
            : a.phase === 'checking' ? `Checking the router still answers after the change…`
            : `Waiting for the router. If this computer is on WiFi, make sure it’s connected (to the new network if you renamed it).`}
          {left > 0 && <span class="faint num"> Old settings come back in {left} s if it can’t be reached.</span>}
        </span>
      </div>
    );
  }
  if (!pending) return null;
  const left = Math.max(0, Math.round(pending.revert_at - now / 1000));
  return (
    <div class="change-bar wait" role="status">
      <ClockCounterClockwise size={16} />
      <span>A change is waiting to be kept. The router puts the old settings back <span class="num">{left > 0 ? `in ${left} s` : 'now'}</span>.</span>
      {canChange.value && (
        <button class="btn small" disabled={busy} onClick={async () => {
          setBusy(true);
          try { await keepChange(); showToast('Change kept.'); }
          catch (e) { showToast(e instanceof ApiError ? e.message : 'That didn’t work.'); }
          finally { setBusy(false); }
        }}>Keep change</button>
      )}
    </div>
  );
}
