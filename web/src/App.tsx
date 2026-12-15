import { useEffect } from 'preact/hooks';
import { me, checkSession, applyTheme } from './state';
import { route } from './route';
import { SignIn } from './pages/SignIn';
import { Home } from './pages/Home';
import { Devices } from './pages/Devices';
import { MapPage } from './pages/MapPage';
import { More } from './pages/More';
import { Soon } from './pages/Soon';
import { Toast } from './ui/toast';
import { Logo } from './ui/Logo';

export function App() {
  useEffect(() => { applyTheme(); void checkSession(); }, []);

  if (me.value === undefined) {
    return <div style={{ minHeight: '100dvh', display: 'grid', placeItems: 'center' }} aria-busy="true"><Logo size={36} /></div>;
  }
  if (me.value === null) return <><SignIn /><Toast /></>;

  const page = route.value;
  return (
    <>
      {page === 'home' ? <Home /> : page === 'devices' ? <Devices /> : page === 'map' ? <MapPage /> : page === 'more' ? <More /> : <Soon page={page} />}
      <Toast />
    </>
  );
}
