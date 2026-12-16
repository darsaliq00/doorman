import { useEffect, useState } from 'preact/hooks';
import type { ComponentType } from 'preact';
import { me, checkSession, applyTheme } from './state';
import { route, type Page } from './route';
import { SignIn } from './pages/SignIn';
import { Home } from './pages/Home';
import { More } from './pages/More';
import { Soon } from './pages/Soon';
import { Toast } from './ui/toast';
import { AskDialog } from './ui/ask';
import { Logo } from './ui/Logo';

// Home and sign-in come with the first load; other pages are fetched the
// first time they're opened, so the first page stays small however many
// pages the app gets.
const LAZY: Partial<Record<Page, () => Promise<ComponentType>>> = {
  devices: () => import('./pages/Devices').then((m) => m.Devices),
  map: () => import('./pages/MapPage').then((m) => m.MapPage),
  wifi: () => import('./pages/Wifi').then((m) => m.Wifi),
  internet: () => import('./pages/Internet').then((m) => m.InternetPage),
  router: () => import('./pages/RouterPage').then((m) => m.RouterPage),
  people: () => import('./pages/People').then((m) => m.People),
  store: () => import('./pages/Store').then((m) => m.Store),
  protection: () => import('./pages/Protection').then((m) => m.Protection),
  vpn: () => import('./pages/Vpn').then((m) => m.VpnPage),
};
const loaded: Partial<Record<Page, ComponentType>> = {};

function Lazy({ page }: { page: Page }) {
  const [C, setC] = useState<ComponentType | null>(() => loaded[page] ?? null);
  const [failed, setFailed] = useState(false);
  useEffect(() => {
    if (loaded[page]) return;
    LAZY[page]!().then((c) => { loaded[page] = c; setC(() => c); }).catch(() => setFailed(true));
  }, [page]);
  if (failed) {
    return (
      <div class="page-loading" role="alert">
        <p>This page didn’t load. The router may have been updated.</p>
        <button class="btn quiet small" onClick={() => location.reload()}>Reload</button>
      </div>
    );
  }
  return C ? <C /> : <div class="page-loading" aria-busy="true" />;
}

export function App() {
  useEffect(() => { applyTheme(); void checkSession(); }, []);

  if (me.value === undefined) {
    return <div style={{ minHeight: '100dvh', display: 'grid', placeItems: 'center' }} aria-busy="true"><Logo size={36} /></div>;
  }
  if (me.value === null) return <><SignIn /><Toast /></>;

  const page = route.value;
  return (
    <>
      {page === 'home' ? <Home /> : page === 'more' ? <More /> : LAZY[page] ? <Lazy key={page} page={page} /> : <Soon page={page} />}
      <Toast />
      <AskDialog />
    </>
  );
}
