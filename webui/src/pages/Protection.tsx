import { useState } from 'preact/hooks';
import { ShieldCheck, ShieldSlash, ArrowSquareOut, ArrowClockwise, WarningCircle, Prohibit, Check } from '@phosphor-icons/react';
import { get, post, ApiError } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { canChange } from '../state';
import { change } from '../change';
import { showToast } from '../ui/toast';
import { Switch } from '../ui/Switch';
import { ask } from '../ui/ask';
import { go } from '../route';

type Count = { name: string; count: number };
type Filter = { id: number; name: string; url: string; enabled: boolean; rules: number; updated: string };
type Agh = {
  installed: boolean; running?: boolean; port?: number; connected?: boolean; needs_setup?: boolean; dns_port?: number | null; wired?: boolean;
  error?: string; login?: boolean; version?: string; protection?: boolean; paused_ms?: number; queries?: number; blocked?: number; avg_ms?: number;
  top_blocked?: Count[]; top_clients?: Count[]; filters?: Filter[]; user_rules?: number;
};
type Query = { time: string; domain: string; client: string; blocked: boolean; reason: string; rule: string };

const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
const useAgh = () => useShared<Agh>('adguard', () => get<Agh>('adguard'), 15000);

export function Protection() {
  const agh = useAgh();
  const a = agh.data;
  return (
    <Shell title="Protection">
      {agh.error ? <div class="panel"><div class="empty" role="alert"><WarningCircle size={24} /><p>{agh.error}</p></div></div>
        : !a ? <div class="panel"><div class="panel-body"><span class="skel" style={{ width: '100%', height: '200px' }} /></div></div>
        : !a.installed ? <NotInstalled />
        : a.needs_setup ? <Setup first />
        : !a.connected || a.login ? <Setup />
        : !a.running ? <Notice text="AdGuard Home is installed but not running. Restart the router, or start it in LuCI (System, Startup)." />
        : a.error ? <Notice text={a.error} />
        : <Dashboard a={a} />}
    </Shell>
  );
}

function Notice({ text }: { text: string }) {
  return <section class="panel"><div class="empty" role="alert"><WarningCircle size={24} /><p>{text}</p></div></section>;
}

function NotInstalled() {
  const can = canChange.value;
  return (
    <section class="panel intro">
      <div class="panel-body form">
        <h2><ShieldCheck size={20} class="h-icon" />Block ads and trackers on every device</h2>
        <p class="muted">AdGuard Home answers the network’s DNS and drops requests to ad and tracking servers, for phones, TVs and computers alike, with no app on them. It needs about 35 MB of space and works best on routers with 256 MB of memory or more.</p>
        {can ? (
          <div class="actions-row">
            <button class="btn small" onClick={async () => {
              try { await post('pkg_install', { name: 'adguardhome' }); showToast('Installing AdGuard Home. Follow it in the Store.'); go('store'); }
              catch (e) { showToast(msg(e)); }
            }}>Install AdGuard Home</button>
          </div>
        ) : <p class="faint">An admin can install it.</p>}
      </div>
    </section>
  );
}

// First run: choose the AdGuard Home login. Later: give it, if Doorman lost it.
function Setup({ first = false }: { first?: boolean }) {
  const can = canChange.value;
  const [user, setUser] = useState('admin');
  const [pass, setPass] = useState('');
  const [busy, setBusy] = useState(false);
  const bad = !user.trim() || (first ? pass.length < 8 : !pass);
  if (!can) return <Notice text={first ? 'AdGuard Home is installed but not set up yet. An admin can set it up here.' : 'Doorman needs the AdGuard Home login to show it. An admin can enter it here.'} />;
  return (
    <section class="panel intro">
      <form class="panel-body form" onSubmit={async (e) => {
        e.preventDefault();
        if (bad) return;
        setBusy(true);
        try { await post(first ? 'adguard_setup' : 'adguard_login', { user: user.trim(), pass }); await refreshShared('adguard'); showToast(first ? 'AdGuard Home is set up.' : 'Connected.'); }
        catch (err) { showToast(msg(err)); }
        finally { setBusy(false); }
      }}>
        <h2><ShieldCheck size={20} class="h-icon" />{first ? 'Set up AdGuard Home' : 'Connect AdGuard Home'}</h2>
        <p class="muted">{first
          ? 'Choose a login for AdGuard Home’s own pages. Doorman keeps it on the router to show you what’s blocked; you only need it to open AdGuard Home directly.'
          : 'Doorman doesn’t have AdGuard Home’s login (it was set up elsewhere, or the password changed). Enter it once; it stays on the router.'}</p>
        <div class="two">
          <div class="field"><label for="agh-u">Username</label><input id="agh-u" class="input" autoComplete="off" value={user} onInput={(e) => setUser((e.target as HTMLInputElement).value)} /></div>
          <div class="field"><label for="agh-p">Password</label><input id="agh-p" class="input" type="password" autoComplete={first ? 'new-password' : 'off'} value={pass} onInput={(e) => setPass((e.target as HTMLInputElement).value)} />
            {first && <p class="help">At least 8 characters.</p>}</div>
        </div>
        <div class="actions-row"><button class="btn small" disabled={busy || bad}>{busy ? 'Working…' : first ? 'Set up' : 'Connect'}</button></div>
      </form>
    </section>
  );
}

function Dashboard({ a }: { a: Agh }) {
  const can = canChange.value;
  const [busy, setBusy] = useState(false);
  const pct = a.queries ? Math.round(((a.blocked ?? 0) / a.queries) * 1000) / 10 : 0;
  const pausedMin = a.paused_ms ? Math.ceil(a.paused_ms / 60000) : 0;
  const on = !!a.protection && !pausedMin;

  async function protect(enabled: boolean, minutes = 0) {
    setBusy(true);
    try { await post('adguard_set', { enabled, minutes }); await refreshShared('adguard'); showToast(enabled ? 'Blocking is on.' : minutes ? `Blocking paused for ${minutes < 60 ? minutes + ' minutes' : minutes / 60 + ' hour'}.` : 'Blocking is off.'); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(false); }
  }
  async function wire() {
    if (!await ask('Send every device’s DNS through AdGuard Home?', 'The router’s DNS (dnsmasq) forwards to AdGuard Home, so every device is covered without changing its settings. If the router stops answering, it undoes this by itself after 90 seconds.', 'Turn on', false)) return;
    try { await change('adguard_dns', { on: true }, 'Sending DNS through AdGuard Home'); await refreshShared('adguard'); showToast('Every device is covered now.'); }
    catch (e) { showToast(msg(e)); }
  }

  return (
    <div class="split">
      <div class="stack">
        <section class="panel" aria-labelledby="agh-h">
          <div class="panel-head">
            <h2 id="agh-h">AdGuard Home</h2>
            <a class="right btn quiet small" href={`http://${location.hostname}:${a.port}/`} target="_blank" rel="noopener noreferrer"><ArrowSquareOut size={15} />Open</a>
          </div>
          <div class="conn-hero">
              <span class={'big-icon ' + (on ? 'ok' : 'off')}>{on ? <ShieldCheck size={26} /> : <ShieldSlash size={26} />}</span>
              <div class="grow">
                <p class="conn-state">{on ? 'Blocking ads and trackers' : pausedMin ? `Paused, back on in ${pausedMin} min` : 'Blocking is off'}</p>
                <p class="muted">{a.wired ? 'For every device on the network' : 'Only for devices set to use it by hand'}{a.version ? `, version ${a.version}` : ''}</p>
              </div>
              <Switch on={on} disabled={!can || busy} label={on ? 'Blocking on' : 'Blocking off'} onChange={(v) => void protect(v)} />
          </div>
          <div class="panel-body form">
            {!a.wired && can && <div class="tip"><p>Devices don’t use AdGuard Home yet: the router still answers DNS itself.</p><button class="btn small" onClick={() => void wire()}>Use it for every device</button></div>}
            {can && on && (
              <div class="actions-row">
                <span class="faint">Pause</span>
                <button class="btn quiet small" disabled={busy} onClick={() => void protect(false, 10)}>10 min</button>
                <button class="btn quiet small" disabled={busy} onClick={() => void protect(false, 60)}>1 hour</button>
              </div>
            )}
            <div class="readings">
              <div><span class="k">Requests</span><span class="v num">{(a.queries ?? 0).toLocaleString()}</span></div>
              <div><span class="k">Blocked</span><span class="v num">{(a.blocked ?? 0).toLocaleString()}</span><span class="of num">{pct}% of requests</span></div>
              <div><span class="k">Answer time</span><span class="v num">{Math.round(a.avg_ms ?? 0)} ms</span><span class="of">on average</span></div>
            </div>
            <p class="help">Last 24 hours, counted by AdGuard Home.</p>
          </div>
        </section>
        <section class="panel" aria-labelledby="top-h">
          <div class="panel-head"><h2 id="top-h">Most blocked</h2></div>
          <Bars list={a.top_blocked ?? []} empty="Nothing blocked yet." />
          <div class="panel-head"><h2>Busiest devices</h2></div>
          <Bars list={a.top_clients ?? []} empty="No requests yet." />
        </section>
      </div>
      <div class="stack">
        <QueryLog />
        <Filters a={a} />
      </div>
    </div>
  );
}

function Bars({ list, empty }: { list: Count[]; empty: string }) {
  if (!list.length) return <p class="panel-body muted">{empty}</p>;
  const max = Math.max(...list.map((x) => x.count));
  return (
    <ol class="bars">
      {list.slice(0, 6).map((x) => (
        <li><span class="name">{x.name}</span><span class="num faint">{x.count.toLocaleString()}</span><span class="bar"><span style={{ width: (x.count / max) * 100 + '%' }} /></span></li>
      ))}
    </ol>
  );
}

function QueryLog() {
  const log = useShared<{ entries: Query[] }>('adguard_log', () => get<{ entries: Query[] }>('adguard_log', { n: '40' }), 10000);
  const can = canChange.value;
  const [only, setOnly] = useState(false);

  async function rule(domain: string, action: 'block' | 'allow') {
    try { await post('adguard_rule', { domain, action }); showToast(action === 'block' ? `${domain} is blocked now.` : `${domain} is allowed now.`); void refreshShared('adguard_log'); void refreshShared('adguard'); }
    catch (e) { showToast(msg(e)); }
  }
  const list = (log.data?.entries ?? []).filter((q) => !only || q.blocked);
  return (
    <section class="panel" aria-labelledby="ql-h">
      <div class="panel-head">
        <h2 id="ql-h">Latest requests</h2>
        <div class="right segmented small" role="group" aria-label="Show">
          <button aria-pressed={!only} onClick={() => setOnly(false)}>All</button>
          <button aria-pressed={only} onClick={() => setOnly(true)}>Blocked</button>
        </div>
      </div>
      {log.error ? <p class="panel-body error-text">{log.error}</p>
        : !log.data ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '180px' }} /></div>
        : !list.length ? <p class="panel-body muted">Nothing yet.</p> : (
        <ul class="rows query-log">
          {list.slice(0, 40).map((q) => (
            <li class="row">
              <span class={'dot ' + (q.blocked ? 'bad' : 'ok')} aria-label={q.blocked ? 'Blocked' : 'Allowed'} />
              <span class="text">
                <span class="title mono">{q.domain}</span>
                <span class="sub">{q.client}, {new Date(q.time).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })}</span>
              </span>
              {can && (q.blocked
                ? <button class="btn quiet small" onClick={() => void rule(q.domain, 'allow')}><Check size={15} />Allow</button>
                : <button class="btn quiet small" onClick={() => void rule(q.domain, 'block')}><Prohibit size={15} />Block</button>)}
            </li>
          ))}
        </ul>
      )}
    </section>
  );
}

function Filters({ a }: { a: Agh }) {
  const can = canChange.value;
  const [busy, setBusy] = useState(false);
  const [domain, setDomain] = useState('');
  const good = /^[a-z0-9.-]{1,253}$/.test(domain.trim().toLowerCase()) && domain.includes('.');

  async function act(name: string, body: object, done: string) {
    setBusy(true);
    try { await post(name, body); await refreshShared('adguard'); showToast(done); return true; }
    catch (e) { showToast(msg(e)); return false; }
    finally { setBusy(false); }
  }
  return (
    <section class="panel" aria-labelledby="fl-h">
      <div class="panel-head">
        <h2 id="fl-h">Block lists</h2>
        {can && <button class="right btn quiet small" disabled={busy} onClick={() => void act('adguard_refresh', {}, 'Block lists checked for updates.')}><ArrowClockwise size={15} />Update</button>}
      </div>
      <div class="rows">
        {(a.filters ?? []).map((f) => (
          <div class="row">
            <span class="text">
              <span class="title">{f.name}</span>
              <span class="sub num">{f.rules.toLocaleString()} rules{f.updated ? `, updated ${new Date(f.updated).toLocaleDateString()}` : ''}</span>
            </span>
            <Switch on={f.enabled} disabled={!can || busy} label={`${f.name} ${f.enabled ? 'on' : 'off'}`} onChange={(on) => void act('adguard_filter', { url: f.url, enabled: on }, on ? `${f.name} is on.` : `${f.name} is off.`)} />
          </div>
        ))}
      </div>
      {can && (
        <form class="panel-body form" onSubmit={async (e) => {
          e.preventDefault();
          if (good && await act('adguard_rule', { domain: domain.trim().toLowerCase(), action: (e.submitter as HTMLButtonElement)?.value || 'block' }, 'Saved.')) setDomain('');
        }}>
          <div class="field">
            <label for="agh-d">Block or allow a site</label>
            <input id="agh-d" class="input mono" placeholder="example.com" autoComplete="off" value={domain} onInput={(e) => setDomain((e.target as HTMLInputElement).value)} />
            <p class="help">Covers its subdomains too. {a.user_rules ? `${a.user_rules} of your own rules so far.` : ''}</p>
          </div>
          <div class="actions-row">
            <button class="btn small" name="action" value="block" disabled={busy || !good}>Block</button>
            <button class="btn quiet small" name="action" value="allow" disabled={busy || !good}>Allow</button>
          </div>
        </form>
      )}
    </section>
  );
}
