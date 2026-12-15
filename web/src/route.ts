import { signal } from '@preact/signals';

// Pages live in the URL's #fragment (#/devices), so the router's web server
// needs no rules for them and Back/Forward work.
export type Page = 'home' | 'devices' | 'wifi' | 'internet' | 'network' | 'protection' | 'store' | 'router' | 'people' | 'more';
const PAGES: Page[] = ['home', 'devices', 'wifi', 'internet', 'network', 'protection', 'store', 'router', 'people', 'more'];

function read(): Page {
  const p = location.hash.replace(/^#\/?/, '').split(/[/?]/)[0] as Page;
  return PAGES.includes(p) ? p : 'home';
}

export const route = signal<Page>(read());
addEventListener('hashchange', () => {
  route.value = read();
  document.getElementById('content')?.focus?.();
  scrollTo(0, 0);
});
