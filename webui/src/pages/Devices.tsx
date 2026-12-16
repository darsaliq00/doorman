import { useMemo, useState } from 'preact/hooks';
import { MagnifyingGlass, CaretUp, CaretDown, WarningCircle, Devices as DevicesIcon } from '@phosphor-icons/react';
import { label, type Device } from '../api';
import { Shell } from '../Shell';
import { useDevices, useSpeed, useNetMap, deviceIcon, status, connection } from '../devices';
import { rate, ago } from '../format';
import { routeArg, go } from '../route';
import { DevicePanel } from './DevicePanel';

type Filter = 'all' | 'online' | 'pending' | 'blocked' | 'paused';
type SortKey = 'name' | 'status' | 'speed' | 'ip' | 'seen';

const FILTERS: [Filter, string][] = [['all', 'All'], ['online', 'Online'], ['pending', 'Waiting'], ['blocked', 'Blocked'], ['paused', 'Paused']];
const ORDER = { pending: 0, online: 1, bedtime: 2, paused: 3, offline: 4, blocked: 5 };

const ipNum = (ip: string) => ip.split('.').reduce((a, b) => a * 256 + (+b || 0), 0);

export function Devices() {
  const list = useDevices();
  const speed = useSpeed();
  const nm = useNetMap();
  const netmap = { data: nm.data || null };
  const [filter, setFilter] = useState<Filter>('all');
  const [q, setQ] = useState('');
  const [sort, setSort] = useState<{ key: SortKey; desc: boolean }>({ key: 'status', desc: false });

  const all = list.data?.devices ?? [];
  const bps = speed.data?.bps ?? {};
  const total = (d: Device) => (bps[d.mac]?.down ?? 0) + (bps[d.mac]?.up ?? 0);

  const counts = useMemo(() => ({
    all: all.length,
    online: all.filter((d) => d.online).length,
    pending: all.filter((d) => d.state === 'pending').length,
    blocked: all.filter((d) => d.state === 'blocked').length,
    paused: all.filter((d) => d.state === 'approved' && (d.paused || d.paused_now)).length,
  }), [all]);

  const shown = useMemo(() => {
    const words = q.trim().toLowerCase();
    let rows = all.filter((d) => {
      if (filter === 'online' && !d.online) return false;
      if (filter === 'pending' && d.state !== 'pending') return false;
      if (filter === 'blocked' && d.state !== 'blocked') return false;
      if (filter === 'paused' && !(d.state === 'approved' && (d.paused || d.paused_now))) return false;
      if (words && !`${d.name} ${d.hostname} ${d.ip} ${d.mac}`.toLowerCase().includes(words)) return false;
      return true;
    });
    const cmp: Record<SortKey, (a: Device, b: Device) => number> = {
      name: (a, b) => label(a).localeCompare(label(b)),
      status: (a, b) => ORDER[status(a).key] - ORDER[status(b).key] || total(b) - total(a) || label(a).localeCompare(label(b)),
      speed: (a, b) => total(a) - total(b),
      ip: (a, b) => ipNum(a.ip) - ipNum(b.ip),
      seen: (a, b) => (a.online ? 1e12 : a.last_seen) - (b.online ? 1e12 : b.last_seen),
    };
    rows = [...rows].sort(cmp[sort.key]);
    if (sort.desc) rows.reverse();
    return rows;
  }, [all, filter, q, sort, bps]);

  const open = routeArg.value ? all.find((d) => d.mac === routeArg.value) : undefined;

  function Th({ k, children, class: cls }: { k: SortKey; children: string; class?: string }) {
    const on = sort.key === k;
    const Caret = on && sort.desc ? CaretDown : CaretUp;
    return (
      <th class={cls} aria-sort={on ? (sort.desc ? 'descending' : 'ascending') : 'none'}>
        <button class="th-btn" onClick={() => setSort({ key: k, desc: on ? !sort.desc : k === 'speed' || k === 'seen' })}>
          {children}<Caret size={12} weight="bold" class={on ? '' : 'th-off'} />
        </button>
      </th>
    );
  }

  const search = (
    <label class="search">
      <MagnifyingGlass size={16} />
      <span class="sr">Search devices</span>
      <input type="search" placeholder="Name, IP or MAC" value={q} onInput={(e) => setQ((e.target as HTMLInputElement).value)} />
    </label>
  );

  return (
    <Shell title="Devices" waiting={counts.pending} right={search}>
      <div class="filters" role="group" aria-label="Show">
        {FILTERS.map(([f, name]) => (
          <button class="chip" aria-pressed={filter === f} onClick={() => setFilter(f)}>
            {name}<span class="num">{counts[f]}</span>
          </button>
        ))}
      </div>

      {list.error && !list.data ? (
        <div class="panel empty" role="alert">
          <WarningCircle size={24} />
          <h3>Can’t load the devices</h3>
          <p>{list.error}</p>
          <button class="btn quiet small" onClick={() => void list.refresh()}>Try again</button>
        </div>
      ) : (
        <div class="panel table-wrap">
          <table class="table">
            <thead>
              <tr>
                <Th k="name">Device</Th>
                <Th k="status">Status</Th>
                <th class="hide-sm">Connection</th>
                <Th k="ip" class="hide-sm">IP address</Th>
                <Th k="speed" class="right hide-sm">Speed now</Th>
                <Th k="seen" class="hide-md right">Last seen</Th>
              </tr>
            </thead>
            <tbody>
              {!list.data && [0, 1, 2, 3, 4].map(() => (
                <tr class="skel-row"><td colSpan={6}><span class="skel" style={{ width: '100%', height: '18px' }} /></td></tr>
              ))}
              {shown.map((d) => {
                const I = deviceIcon(d);
                const st = status(d);
                const r = bps[d.mac];
                const link = netmap.data?.links[d.mac];
                return (
                  <tr class={open?.mac === d.mac ? 'sel' : ''} onClick={() => go('devices', d.mac)}>
                    <td>
                      <a class="dev-cell" href={'#/devices/' + encodeURIComponent(d.mac)} onClick={(e) => e.stopPropagation()}>
                        <span class={'dev-icon' + (st.key === 'pending' ? ' waiting' : '')}><I size={18} /></span>
                        <span class="text">
                          <span class="title">{label(d)}</span>
                          <span class="sub mono">{d.name && d.hostname ? d.hostname : d.mac}</span>
                        </span>
                      </a>
                    </td>
                    <td><span class={'badge ' + st.tone}>{st.label}</span></td>
                    <td class="hide-sm muted">{d.online ? connection(link, netmap.data) || '-' : '-'}</td>
                    <td class="hide-sm mono">{d.ip || '-'}</td>
                    <td class="right num hide-sm">
                      {r && (r.down > 0 || r.up > 0)
                        ? <span class="rate"><span class="down">{rate(r.down)}</span><span class="up">{rate(r.up)}</span></span>
                        : <span class="faint">-</span>}
                    </td>
                    <td class="hide-md right muted">{d.online ? 'Now' : d.last_seen ? ago(d.last_seen) : 'Never'}</td>
                  </tr>
                );
              })}
            </tbody>
          </table>
          {list.data && shown.length === 0 && (
            <div class="empty">
              <DevicesIcon size={24} />
              <h3>{q ? 'Nothing matches' : 'No devices here'}</h3>
              <p>{q ? `No device has “${q}” in its name, IP or MAC.` : filter === 'pending' ? 'New devices wait here until you approve them.' : 'Try another filter.'}</p>
            </div>
          )}
        </div>
      )}

      {open && <DevicePanel device={open} link={netmap.data?.links[open.mac]} map={netmap.data} rate={bps[open.mac]} onClose={() => go('devices')} />}
      {routeArg.value && list.data && !open && (
        <div class="toast" role="status">That device isn’t on this router any more.</div>
      )}
    </Shell>
  );
}
