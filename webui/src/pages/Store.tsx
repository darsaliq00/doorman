import { useEffect, useRef, useState } from 'preact/hooks';
import {
  MagnifyingGlass, ArrowLeft, Package, ShieldCheck, LockKey, Lightning, Wrench, ChartLine, HardDrives, PaintBrush,
  TerminalWindow, Network, Toolbox, ArrowCircleUp, CheckCircle, WarningCircle, X, type Icon,
} from '@phosphor-icons/react';
import { get, post, ApiError } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { canChange } from '../state';
import { showToast } from '../ui/toast';
import { ask } from '../ui/ask';
import { bytes } from '../format';

export type Pkg = {
  name: string; version: string; size: number; category: string; description: string;
  installed: boolean; installed_version: string | null; protected: boolean; update?: { from: string; to: string };
};
type Storage = { total_kb: number; used_kb: number; free_kb: number };
type Home = {
  manager: 'apk' | 'opkg'; total: number; storage: Storage | null; updates_allowed: boolean; top: Pkg[]; updates: Pkg[];
  categories: { id: string; title: string; count: number }[]; groups: { title: string; packages: Pkg[] }[];
};
type Details = Pkg & { license: string; url: string; depends: string[]; storage: Storage | null };
type Item = { name: string; action: string; state: 'queued' | 'running' | 'done' | 'failed' | string; phase: string | null; percent: number | null };
type Job = { state: 'idle' | 'running' | 'done' | 'failed'; items?: Item[]; count?: number; finished_count?: number; current?: string | null; percent?: number | null; output?: string };

const CAT_ICON: Record<string, Icon> = {
  vpn: LockKey, privacy: ShieldCheck, speed: Lightning, tools: Wrench, monitor: ChartLine, storage: HardDrives,
  themes: PaintBrush, shell: TerminalWindow, network: Network, utilities: Toolbox, luciapps: Package, web: Network,
};
const ACTION_WORD: Record<string, [string, string]> = {
  install: ['Installing', 'Installed'], remove: ['Removing', 'Removed'], update: ['Updating', 'Updated'], refresh: ['Refreshing', 'Refreshed'],
};
const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
const useHome = () => useShared<Home>('pkg_home', () => get<Home>('pkg_home'), 600000);

type View = { kind: 'home' } | { kind: 'installed' } | { kind: 'updates' } | { kind: 'category'; id: string; title: string } | { kind: 'search'; q: string };

export function Store() {
  const home = useHome();
  const [view, setView] = useState<View>({ kind: 'home' });
  const [q, setQ] = useState('');
  const [open, setOpen] = useState<string | null>(null);

  useEffect(() => {
    const t = setTimeout(() => setView(q.trim().length >= 2 ? { kind: 'search', q: q.trim() } : (v) => (v.kind === 'search' ? { kind: 'home' } : v)), 300);
    return () => clearTimeout(t);
  }, [q]);

  const search = (
    <label class="search">
      <MagnifyingGlass size={16} />
      <span class="sr">Search packages</span>
      <input type="search" placeholder="Search packages" value={q} onInput={(e) => setQ((e.target as HTMLInputElement).value)} />
    </label>
  );
  const h = home.data;
  const back = () => { setQ(''); setView({ kind: 'home' }); };

  return (
    <Shell title="Store" right={search}>
      <JobPanel />
      {home.error ? <div class="panel"><div class="empty" role="alert"><WarningCircle size={24} /><p>{home.error}</p></div></div>
        : !h ? <div class="panel"><div class="panel-body"><span class="skel" style={{ width: '100%', height: '220px' }} /></div></div> : (
        <>
          <div class="store-bar">
            <div class="segmented" role="group" aria-label="Show">
              <button aria-pressed={view.kind === 'home' || view.kind === 'category' || view.kind === 'search'} onClick={back}>Discover</button>
              <button aria-pressed={view.kind === 'installed'} onClick={() => setView({ kind: 'installed' })}>Installed</button>
              <button aria-pressed={view.kind === 'updates'} onClick={() => setView({ kind: 'updates' })}>Updates{h.updates.length ? <span class="num"> {h.updates.length}</span> : null}</button>
            </div>
            {h.storage && <StorageMeter s={h.storage} />}
          </div>

          {view.kind === 'home' && (
            <>
              <section class="panel" aria-labelledby="cat-h">
                <div class="panel-head"><h2 id="cat-h">Browse</h2><span class="right faint num">{h.total.toLocaleString()} packages</span></div>
                <div class="cats">
                  {h.categories.map((c) => {
                    const I = CAT_ICON[c.id] ?? Package;
                    return (
                      <button class="cat" onClick={() => setView({ kind: 'category', id: c.id, title: c.title })}>
                        <I size={18} /><span class="title">{c.title}</span><span class="faint num">{c.count}</span>
                      </button>
                    );
                  })}
                </div>
              </section>
              {h.groups.map((g) => (
                <section class="panel" aria-label={g.title}>
                  <div class="panel-head"><h2>{g.title}</h2></div>
                  <PkgList list={g.packages} open={open} setOpen={setOpen} />
                </section>
              ))}
            </>
          )}
          {view.kind === 'category' && <Listing title={view.title} onBack={back} load={() => get<{ packages: Pkg[] }>('pkg_category', { id: view.id, n: '300' }).then((r) => r.packages)} cacheKey={'cat:' + view.id} open={open} setOpen={setOpen} />}
          {view.kind === 'search' && <Listing title={`Results for “${view.q}”`} onBack={back} load={() => get<{ results: Pkg[] }>('pkg_search', { q: view.q, n: '60' }).then((r) => r.results)} cacheKey={'q:' + view.q} open={open} setOpen={setOpen} empty="Nothing found. Try a shorter word, or the package’s exact name." />}
          {view.kind === 'installed' && <Listing title="Installed" load={() => get<{ packages: Pkg[] }>('pkg_installed').then((r) => r.packages.filter((p) => !/^(kmod-|lib)/.test(p.name)))} cacheKey="installed" open={open} setOpen={setOpen} note="Libraries and kernel modules are left out." />}
          {view.kind === 'updates' && <Updates h={h} open={open} setOpen={setOpen} />}
        </>
      )}
    </Shell>
  );
}

function StorageMeter({ s }: { s: Storage }) {
  const used = Math.round((s.used_kb / s.total_kb) * 100);
  return (
    <div class="storage" title={`${bytes(s.used_kb * 1024)} used of ${bytes(s.total_kb * 1024)}`}>
      <span class="muted">{bytes(s.free_kb * 1024)} free</span>
      <span class="meter" role="meter" aria-label="Space used for packages" aria-valuenow={used} aria-valuemin={0} aria-valuemax={100}><span style={{ width: used + '%' }} /></span>
    </div>
  );
}

// Lists that load once per view; the store's catalogue changes only after a job.
const cache = new Map<string, Pkg[]>();

function Listing({ title, load, cacheKey, onBack, open, setOpen, empty, note }: {
  title: string; load: () => Promise<Pkg[]>; cacheKey: string; onBack?: () => void; open: string | null; setOpen: (n: string | null) => void; empty?: string; note?: string;
}) {
  const [list, setList] = useState<Pkg[] | null>(cache.get(cacheKey) ?? null);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => {
    let live = true;
    setErr(null);
    load().then((l) => { cache.set(cacheKey, l); if (live) setList(l); }).catch((e) => live && setErr(msg(e)));
    return () => { live = false; };
  }, [cacheKey]);
  return (
    <section class="panel" aria-label={title}>
      <div class="panel-head">
        {onBack && <button class="icon-btn" aria-label="Back to the store" onClick={onBack}><ArrowLeft size={18} /></button>}
        <h2>{title}</h2>
        {list && <span class="right faint num">{list.length}</span>}
      </div>
      {note && <p class="panel-body help">{note}</p>}
      {err ? <div class="empty" role="alert"><WarningCircle size={24} /><p>{err}</p></div>
        : !list ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '160px' }} /></div>
        : !list.length ? <p class="panel-body muted">{empty ?? 'Nothing here.'}</p>
        : <PkgList list={list} open={open} setOpen={setOpen} />}
    </section>
  );
}

function Updates({ h, open, setOpen }: { h: Home; open: string | null; setOpen: (n: string | null) => void }) {
  const can = canChange.value;
  const apps = h.updates.filter((p) => !p.protected);
  const core = h.updates.filter((p) => p.protected);
  return (
    <section class="panel" aria-labelledby="up-h">
      <div class="panel-head">
        <h2 id="up-h"><ArrowCircleUp size={17} class="h-icon" />Updates</h2>
        {can && apps.length > 1 && h.updates_allowed && <button class="right btn small" onClick={() => void queue('update', apps.map((p) => p.name), `Update ${apps.length} packages?`)}>Update all</button>}
      </div>
      {!h.updates_allowed && <p class="panel-body help">Package updates are turned off for this router (the owner can turn them on in the phone app). OpenWrt recommends a firmware upgrade instead.</p>}
      {!h.updates.length ? <p class="panel-body muted">Everything is up to date.</p> : (
        <>
          <PkgList list={apps} open={open} setOpen={setOpen} />
          {core.length > 0 && <p class="panel-body help">{core.length} core package{core.length > 1 ? 's' : ''} ({core.slice(0, 4).map((p) => p.name).join(', ')}{core.length > 4 ? '…' : ''}) can only be updated with a firmware upgrade, on the Router page: updating them alone can leave the router without a working firewall.</p>}
        </>
      )}
    </section>
  );
}

function PkgList({ list, open, setOpen }: { list: Pkg[]; open: string | null; setOpen: (n: string | null) => void }) {
  return (
    <ul class="rows pkg-list">
      {list.map((p) => (
        <li>
          <button class="row pkg" aria-expanded={open === p.name} onClick={() => setOpen(open === p.name ? null : p.name)}>
            <span class="text">
              <span class="title mono">{p.name}</span>
              <span class="sub">{p.description || 'No description.'}</span>
            </span>
            <span class="pkg-state">
              {p.update ? <span class="badge wait">Update</span> : p.installed ? <span class="badge ok">Installed</span> : p.size ? <span class="faint num">{bytes(p.size)}</span> : null}
            </span>
          </button>
          {open === p.name && <PkgDetails key={p.name + (p.installed_version ?? '')} name={p.name} />}
        </li>
      ))}
    </ul>
  );
}

async function queue(action: 'install' | 'remove' | 'update', names: string[], question?: string, body?: string) {
  if (question && !await ask(question, body ?? '', action === 'remove' ? 'Remove' : action === 'update' ? 'Update' : 'Install', action === 'remove')) return;
  try {
    await post('pkg_' + action, { name: names.join(' ') });
    void refreshShared('pkg_job');
  } catch (e) { showToast(msg(e)); }
}

function PkgDetails({ name }: { name: string }) {
  const can = canChange.value;
  const [d, setD] = useState<Details | null>(null);
  const [err, setErr] = useState<string | null>(null);
  useEffect(() => { get<Details>('pkg_info', { name }).then(setD).catch((e) => setErr(msg(e))); }, [name]);
  if (err) return <p class="row-extra error-text">{err}</p>;
  if (!d) return <div class="row-extra"><span class="skel" style={{ width: '60%', height: '60px' }} /></div>;
  const tooBig = d.storage && !d.installed && d.size / 1024 + 512 > d.storage.free_kb;
  return (
    <div class="row-extra pkg-details">
      <p>{d.description}</p>
      <dl class="facts-list compact">
        <dt>Version</dt><dd class="mono">{d.installed && d.installed_version !== d.version ? `${d.installed_version}, ${d.version} available` : d.version}</dd>
        {d.size > 0 && <><dt>Size</dt><dd class="num">{bytes(d.size)} installed</dd></>}
        {d.license && <><dt>Licence</dt><dd>{d.license}</dd></>}
        {d.depends?.length > 0 && <><dt>Needs</dt><dd class="mono">{d.depends.join(', ')}</dd></>}
        {d.url && <><dt>Website</dt><dd><a href={d.url} target="_blank" rel="noopener noreferrer">{d.url.replace(/^https?:\/\//, '').slice(0, 60)}</a></dd></>}
      </dl>
      {tooBig && <p class="error-text">Not enough space: needs about {bytes(d.size)}, {bytes(d.storage!.free_kb * 1024)} free.</p>}
      {can && (
        <div class="actions-row">
          {!d.installed && <button class="btn small" disabled={!!tooBig} onClick={() => void queue('install', [d.name])}>Install</button>}
          {d.installed && d.installed_version !== d.version && !d.protected && <button class="btn small" onClick={() => void queue('update', [d.name])}>Update</button>}
          {d.installed && !d.protected && <button class="btn danger small" onClick={() => void queue('remove', [d.name], `Remove ${d.name}?`, 'Its settings stay on the router, so installing it again later brings them back. Anything that needs it stops working.')}>Remove</button>}
          {d.protected && <p class="help">A core part of OpenWrt: it can’t be removed here, and updates come with firmware upgrades.</p>}
        </div>
      )}
    </div>
  );
}

// Installs, removals and updates run on the router one at a time, in the
// background; this follows the queue, from this page or the phone app.
function JobPanel() {
  const job = useShared<Job>('pkg_job', () => get<Job>('pkg_job'), 2000);
  const j = job.data;
  const was = useRef<string>('idle');
  const [hidden, setHidden] = useState<number>(0);

  useEffect(() => {
    if (!j) return;
    if (was.current === 'running' && j.state !== 'running') {
      cache.clear();
      void refreshShared('pkg_home');
      const one = j.items?.length === 1 ? j.items[0] : null;
      showToast(j.state !== 'done' ? 'It didn’t finish: the log is in the panel at the top.'
        : one ? `${one.name}: ${ACTION_WORD[one.action]?.[1].toLowerCase() ?? 'done'}.` : 'All done.');
    }
    was.current = j.state;
  }, [j?.state]);

  if (!j || j.state === 'idle' || !j.items?.length || hidden === j.items.length + (j.state === 'running' ? 0.5 : 0)) return null;
  const running = j.state === 'running';
  const cur = j.items.find((x) => x.state === 'running');
  return (
    <section class={'panel job ' + j.state} aria-live="polite">
      <div class="panel-head">
        <h2>
          {running ? <span class="spin" aria-hidden="true" /> : j.state === 'done' ? <CheckCircle size={18} class="h-icon ok" /> : <WarningCircle size={18} class="h-icon bad" />}
          {running ? `${ACTION_WORD[cur?.action ?? j.items[0].action]?.[0] ?? 'Working on'} ${cur?.name ?? ''}` : j.state === 'done' ? 'Finished' : 'Didn’t finish'}
        </h2>
        <span class="right faint num">{j.finished_count} of {j.count}</span>
        {!running && <button class="icon-btn" aria-label="Hide" onClick={() => setHidden(j.items!.length)}><X size={17} /></button>}
      </div>
      <div class="panel-body form">
        <span class="meter wide" role="progressbar" aria-valuenow={j.percent ?? 0} aria-valuemin={0} aria-valuemax={100}><span style={{ width: (j.percent ?? 0) + '%' }} /></span>
        {j.items.length > 1 && (
          <ul class="job-items">
            {j.items.map((it) => <li class={it.state}><span class="mono">{it.name}</span><span class="faint">{it.state === 'running' ? (it.phase === 'download' ? 'downloading' : 'installing') + (it.percent != null ? ` ${it.percent}%` : '') : it.state === 'done' ? ACTION_WORD[it.action]?.[1].toLowerCase() : it.state}</span></li>)}
          </ul>
        )}
        {j.state === 'failed' && j.output && <pre class="log">{j.output.slice(-1500)}</pre>}
        {running && canChange.value && <div class="actions-row"><button class="btn quiet small" onClick={() => void post('pkg_cancel').then(() => refreshShared('pkg_job')).catch((e) => showToast(msg(e)))}>Stop after this one</button></div>}
      </div>
    </section>
  );
}
