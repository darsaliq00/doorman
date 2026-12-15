import { clearShared } from './live';
import { signal, computed } from '@preact/signals';
import { get, post, whenSignedOut, type Me } from './api';

/** undefined while checking, null when signed out. */
export const me = signal<Me | null | undefined>(undefined);
export const routerName = signal('');

export const canChange = computed(() => me.value != null && me.value.role !== 'viewer');

whenSignedOut(() => { me.value = null; });

export async function checkSession() {
  try {
    const h = await get<{ router: string; signed_in: boolean }>('web_hello');
    routerName.value = h.router;
    me.value = h.signed_in ? await get<Me>('whoami') : null;
  } catch {
    me.value = null;
  }
}

export async function signIn(how: { password: string } | { key: string }) {
  const r = await post<Me>('web_login', how);
  routerName.value = r.router;
  me.value = r;
}

export async function signOut() {
  try { await post('web_logout'); } finally { me.value = null; clearShared(); }
}

// --- Theme: follows the system unless picked in Settings. ---
export type Theme = 'system' | 'light' | 'dark';
export const theme = signal<Theme>((localStorage.getItem('doorman.theme') as Theme) || 'system');
export function setTheme(t: Theme) {
  theme.value = t;
  localStorage.setItem('doorman.theme', t);
  applyTheme();
}
export function applyTheme() {
  const t = theme.value;
  if (t === 'system') delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = t;
}
