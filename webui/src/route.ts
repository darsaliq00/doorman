import { signal } from '@preact/signals';

// Pages live in the URL's #fragment (#/devices, #/devices/aa:bb:..), so the
// router's web server needs no rules for them and Back/Forward work.
export type Page = 'home' | 'devices' | 'wifi' | 'internet' | 'network' | 'protection' | 'vpn' | 'store' | 'router' | 'people' | 'more' | 'map';
const PAGES: Page[] = ['home', 'devices', 'wifi', 'internet', 'network', 'protection', 'vpn', 'store', 'router', 'people', 'more', 'map'];

function read(): { page: Page; arg: string | null } {
  const [p, arg] = location.hash.replace(/^#\/?/, '').split('/');
  return { page: PAGES.includes(p as Page) ? (p as Page) : 'home', arg: arg ? decodeURIComponent(arg) : null };
}

const first = read();
export const route = signal<Page>(first.page);
/** The part after the page, e.g. the device a Devices link opens. */
export const routeArg = signal<string | null>(first.arg);

addEventListener('hashchange', () => {
  const r = read();
  const pageChanged = r.page !== route.value;
  route.value = r.page;
  routeArg.value = r.arg;
  if (pageChanged) scrollTo(0, 0);
});

export const go = (page: Page, arg?: string | null) => {
  location.hash = '#/' + page + (arg ? '/' + encodeURIComponent(arg) : '');
};
