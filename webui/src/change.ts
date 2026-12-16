import { signal } from '@preact/signals';
import { get, post, ApiError } from './api';
import { refreshShared } from './live';

// Settings that could cut the router off (WiFi, internet, SQM...) go through
// the router's automatic undo (core.uc apply()): the router answers
// { confirm_within: 90 } and puts the old settings back unless this page
// confirms in time. Confirming only works if the router still answers after
// the change, which is the point. Same rule as the phone app's Api.change().

export type Applying = { what: string; phase: 'saving' | 'checking' | 'waiting'; until: number } | null;
/** Shown in a bar at the top while a change is being applied and checked. */
export const applying = signal<Applying>(null);

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

/**
 * Make a change and keep it if the router still answers afterwards.
 * Resolves when kept; throws ApiError with a readable message otherwise.
 */
export async function change<T = unknown>(action: string, body: unknown, what: string): Promise<T> {
  applying.value = { what, phase: 'saving', until: 0 };
  try {
    const r = await post<T & { confirm_within?: number }>(action, body);
    if (!r.confirm_within) return r;
    const until = Date.now() + r.confirm_within * 1000;
    applying.value = { what, phase: 'checking', until };
    // Give WiFi and the network time to come back, then try until shortly
    // before the router would undo it (a computer on WiFi may need to rejoin).
    await sleep(4000);
    let last: unknown = null;
    while (Date.now() < until - 6000) {
      try {
        await get('info');
        await post('confirm');
        void refreshShared('info');
        return r;
      } catch (e) {
        last = e;
        applying.value = { what, phase: 'waiting', until };
        await sleep(3000);
      }
    }
    throw new ApiError('The router stopped answering after the change, so it’s putting the old settings back by itself. '
      + (last instanceof ApiError && last.status === 0 ? 'If this computer is on WiFi, check it’s connected.' : ''), 0);
  } finally {
    applying.value = null;
  }
}

/** Keep a change made elsewhere (another tab, the phone) that is still waiting. */
export async function keepChange() {
  await post('confirm');
  await refreshShared('info');
}
