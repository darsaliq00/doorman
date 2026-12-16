import type { ComponentChildren } from 'preact';
import {
  House, Devices, WifiHigh, Globe, Network, ShieldCheck, LockKey, Storefront, HardDrives, UsersThree,
  SignOut, Sun, Moon, Monitor, DotsThreeOutline, type Icon,
} from '@phosphor-icons/react';
import { Logo } from './ui/Logo';
import { ChangeBar } from './ui/ChangeBar';
import { me, routerName, signOut, theme, setTheme, type Theme } from './state';
import { route, type Page } from './route';

type Item = { page: Page; label: string; icon: Icon; owner?: boolean };

export const NAV: Item[] = [
  { page: 'home', label: 'Home', icon: House },
  { page: 'devices', label: 'Devices', icon: Devices },
  { page: 'wifi', label: 'WiFi', icon: WifiHigh },
  { page: 'internet', label: 'Internet', icon: Globe },
  { page: 'network', label: 'Network', icon: Network },
  { page: 'protection', label: 'Protection', icon: ShieldCheck },
  { page: 'vpn', label: 'VPN', icon: LockKey },
  { page: 'store', label: 'Store', icon: Storefront },
  { page: 'router', label: 'Router', icon: HardDrives },
  { page: 'people', label: 'People', icon: UsersThree },
];
const TABS: Page[] = ['home', 'devices', 'wifi', 'internet'];

const ROLE = { owner: 'Owner', admin: 'Admin', viewer: 'Viewer' } as const;
const NEXT_THEME: Record<Theme, Theme> = { system: 'light', light: 'dark', dark: 'system' };
const THEME_ICON = { system: Monitor, light: Sun, dark: Moon };
const THEME_LABEL = { system: 'Theme: same as this computer', light: 'Theme: light', dark: 'Theme: dark' };

export function Shell({ title, waiting, right, children }: {
  title: string; waiting?: number; right?: ComponentChildren; children: ComponentChildren;
}) {
  const who = me.value!;
  const items = NAV.filter((i) => !i.owner || who.role === 'owner');
  const ThemeIcon = THEME_ICON[theme.value];
  const current = route.value;
  const inMore = !TABS.includes(current);

  return (
    <div class="shell">
      <aside class="rail" aria-label="Doorman">
        <div class="rail-head">
          <Logo size={30} />
          <div>
            <div class="name">{routerName.value || 'Router'}</div>
            <div class="sub">Doorman</div>
          </div>
        </div>
        <nav class="nav">
          {items.map(({ page, label, icon: I }) => (
            <a href={'#/' + page} aria-current={current === page ? 'page' : undefined}>
              <I size={19} weight={current === page ? 'fill' : 'regular'} />
              {label}
              {page === 'devices' && waiting ? <span class="count num" title={`${waiting} waiting for approval`}>{waiting}</span> : null}
            </a>
          ))}
        </nav>
        <div class="rail-foot">
          <div class="who">
            <span class="avatar">{(who.name || '?').slice(0, 1).toUpperCase()}</span>
            <span class="text">
              <span>{who.name}</span>
              {who.name !== ROLE[who.role] && <span class="role">{ROLE[who.role]}</span>}
            </span>
            <button class="icon-btn" title={THEME_LABEL[theme.value]} aria-label={THEME_LABEL[theme.value]} onClick={() => setTheme(NEXT_THEME[theme.value])}>
              <ThemeIcon size={18} />
            </button>
            <button class="icon-btn" title="Sign out" aria-label="Sign out" onClick={() => void signOut()}>
              <SignOut size={18} />
            </button>
          </div>
        </div>
      </aside>

      <div class="main">
        <header class="topbar">
          <h1>{title}</h1>
          <div class="right">{right}</div>
        </header>
        <ChangeBar />
        <main class="content" id="content">{children}</main>
      </div>

      <nav class="tabbar" aria-label="Doorman">
        {TABS.map((p) => {
          const it = NAV.find((n) => n.page === p)!;
          const I = it.icon;
          return (
            <a href={'#/' + p} aria-current={current === p ? 'page' : undefined}>
              <I size={22} weight={current === p ? 'fill' : 'regular'} />{it.label}
            </a>
          );
        })}
        <a href="#/more" aria-current={inMore ? 'page' : undefined}>
          <DotsThreeOutline size={22} weight={inMore ? 'fill' : 'regular'} />More
        </a>
      </nav>
    </div>
  );
}
