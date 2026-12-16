import { useEffect, useRef, useState } from 'preact/hooks';
import { Power, Lightbulb, ArrowSquareOut, DownloadSimple, UploadSimple, ArrowCircleUp, CalendarBlank, Trash, Plus, WarningCircle } from '@phosphor-icons/react';
import { get, post, ApiError } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { useInfo } from '../devices';
import { canChange } from '../state';
import { showToast } from '../ui/toast';
import { Switch } from '../ui/Switch';
import { ask } from '../ui/ask';
import { duration, bytes, days as dayWords, DAYS } from '../format';

type Firmware = {
  available: boolean; install?: string; current?: string; latest?: string; up_to_date?: boolean; blocked?: string | null;
  kept_count?: number | null; kept?: string[]; outside?: { name: string; reinstall: boolean }[]; last_reinstall?: string | null;
};
type Schedule = { id: string; action: string; title: string; time: string; days: string; enabled: boolean };
type Schedules = { schedules: Schedule[]; actions: Record<string, string> };

const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');

export function RouterPage() {
  const info = useInfo();
  const i = info.data;
  const can = canChange.value;
  const [busy, setBusy] = useState('');

  async function restart() {
    if (!await ask('Restart the router?', 'The internet and WiFi go off for about a minute while it starts again. This page comes back by itself.', 'Restart')) return;
    setBusy('reboot');
    try { await post('reboot'); showToast('Restarting. Back in about a minute.'); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(''); }
  }

  async function lights(on: boolean) {
    setBusy('lights');
    try { await post('lights', { on }); await refreshShared('info'); showToast(on ? 'Lights are on.' : 'Lights are off.'); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(''); }
  }

  // LuCI signed in as root, with a session the router makes: no password typed.
  async function luci() {
    setBusy('luci');
    const tab = window.open('about:blank', '_blank');
    try {
      const r = await post<{ sid: string; cookie: string }>('luci_session');
      if (!/^[0-9a-f]{32}$/.test(r.sid) || !/^sysauth_https?$/.test(r.cookie)) throw new ApiError('The router sent an unexpected answer.', 0);
      document.cookie = `${r.cookie}=${r.sid}; path=/cgi-bin/luci; SameSite=Strict${location.protocol === 'https:' ? '; Secure' : ''}`;
      if (tab) tab.location.href = '/cgi-bin/luci/'; else location.href = '/cgi-bin/luci/';
    } catch (e) { tab?.close(); showToast(msg(e)); }
    finally { setBusy(''); }
  }

  return (
    <Shell title="Router">
      <div class="split">
        <div class="stack">
          <section class="panel" aria-labelledby="about-h">
            <div class="panel-head"><h2 id="about-h">This router</h2></div>
            {!i ? (info.error ? <div class="empty" role="alert"><WarningCircle size={24} /><p>{info.error}</p></div>
              : <div class="panel-body"><span class="skel" style={{ width: '100%', height: '140px' }} /></div>) : (
              <dl class="facts-list">
                <dt>Model</dt><dd>{i.model || 'Unknown'}</dd>
                <dt>Firmware</dt><dd>{i.firmware}</dd>
                <dt>Kernel</dt><dd class="mono">{i.kernel}</dd>
                <dt>Platform</dt><dd class="mono">{i.target}</dd>
                <dt>On for</dt><dd>{duration(i.uptime)}</dd>
                <dt>Load</dt><dd class="num">{i.load.map((x) => x.toFixed(2)).join(', ')} <span class="faint">(1, 5, 15 minutes)</span></dd>
                <dt>Memory</dt><dd class="num">{bytes(i.memory.available)} free of {bytes(i.memory.total)}</dd>
                {i.temperature != null && <><dt>Temperature</dt><dd class="num">{Math.round(i.temperature)} °C</dd></>}
              </dl>
            )}
          </section>

          <Firmware />
          <Schedules />
        </div>

        <div class="stack">
          <section class="panel" aria-labelledby="ctl-h">
            <div class="panel-head"><h2 id="ctl-h">Controls</h2></div>
            <div class="rows">
              <div class="row">
                <span class="dev-icon"><Lightbulb size={18} /></span>
                <span class="text"><span class="title">Lights</span><span class="sub">All the lights on the router, port lights too</span></span>
                <Switch on={i?.lights_on ?? true} disabled={!can || !i || busy === 'lights'} label={`Lights ${i?.lights_on ? 'on' : 'off'}`} onChange={(on) => void lights(on)} />
              </div>
              <div class="row">
                <span class="dev-icon"><ArrowSquareOut size={18} /></span>
                <span class="text"><span class="title">LuCI</span><span class="sub">OpenWrt’s own settings pages, for everything else</span></span>
                {can ? <button class="btn quiet small" disabled={busy === 'luci'} onClick={() => void luci()}>Open</button>
                  : <a class="btn quiet small" href="/cgi-bin/luci/" target="_blank" rel="noopener">Open</a>}
              </div>
              <div class="row">
                <span class="dev-icon"><Power size={18} /></span>
                <span class="text"><span class="title">Restart</span><span class="sub">Internet and WiFi go off for about a minute</span></span>
                {can && <button class="btn danger small" disabled={busy === 'reboot'} onClick={() => void restart()}>Restart</button>}
              </div>
            </div>
          </section>
          <Backup />
        </div>
      </div>
    </Shell>
  );
}

function Firmware() {
  const can = canChange.value;
  const [fw, setFw] = useState<Firmware | null>(null);
  const [checking, setChecking] = useState(false);
  const [log, setLog] = useState<string | null>(null);
  const timer = useRef(0);

  useEffect(() => () => clearInterval(timer.current), []);

  async function check() {
    setChecking(true);
    try { setFw(await get<Firmware>('firmware')); }
    catch (e) { showToast(msg(e)); }
    finally { setChecking(false); }
  }

  async function upgrade() {
    if (!fw?.latest) return;
    const outside = fw.outside?.map((o) => o.name).join(', ');
    if (!await ask(`Upgrade to OpenWrt ${fw.latest}?`,
      `The router builds the new firmware with your packages, installs it and restarts: allow 10 to 20 minutes, with no internet for part of it. Settings stay. ${outside ? `These are put back after the restart: ${outside}. ` : ''}Don’t turn the router off meanwhile.`, 'Upgrade')) return;
    try {
      await post('firmware_upgrade');
      setLog('Starting…');
      timer.current = window.setInterval(async () => {
        try { setLog((await get<{ log: string }>('firmware_log')).log || 'Starting…'); }
        catch { setLog((l) => (l ?? '') + '\nThe router isn’t answering: it’s probably installing and restarting. This page comes back when it does.'); clearInterval(timer.current); }
      }, 4000);
    } catch (e) { showToast(msg(e)); }
  }

  return (
    <section class="panel" aria-labelledby="fw-h">
      <div class="panel-head">
        <h2 id="fw-h"><ArrowCircleUp size={17} class="h-icon" />Firmware</h2>
        {!log && <button class="right btn quiet small" disabled={checking} onClick={() => void check()}>{checking ? 'Checking…' : 'Check for updates'}</button>}
      </div>
      <div class="panel-body form">
        {log != null ? (
          <><p class="muted">Upgrading. Leave the router on.</p><pre class="log">{log}</pre></>
        ) : checking ? (
          <div class="testing" role="status"><span class="bar-run" /><p class="muted">Asking OpenWrt for the newest firmware for this router. Can take half a minute.</p></div>
        ) : !fw ? (
          <p class="muted">Checks OpenWrt for a newer release. Upgrades keep your settings and installed packages.</p>
        ) : !fw.available ? (
          <p>Needs the owut package on the router. Install it from the phone app (Router, Firmware).</p>
        ) : fw.up_to_date ? (
          <p>Up to date: OpenWrt <b>{fw.current}</b>.</p>
        ) : (
          <>
            <p>OpenWrt <b>{fw.latest}</b> is out. This router has <b>{fw.current}</b>.</p>
            {fw.blocked ? <p class="error-text">Can’t upgrade now: {fw.blocked}</p> : <>
              {fw.kept?.length ? <p class="help">Built into the new firmware: {fw.kept.slice(0, 8).join(', ')}{fw.kept.length > 8 ? ` and ${fw.kept.length - 8} more` : ''}.</p> : null}
              {fw.outside?.length ? <p class="help">Put back after the restart: {fw.outside.map((o) => o.name + (o.reinstall ? '' : ' (by hand)')).join(', ')}.</p> : null}
              {can && <div class="actions-row"><button class="btn small" onClick={() => void upgrade()}>Upgrade</button></div>}
            </>}
          </>
        )}
      </div>
    </section>
  );
}

function Backup() {
  const can = canChange.value;
  const [busy, setBusy] = useState('');
  const file = useRef<HTMLInputElement>(null);

  async function download() {
    setBusy('backup');
    try {
      const r = await post<{ name: string; b64: string }>('backup');
      const bin = Uint8Array.from(atob(r.b64), (c) => c.charCodeAt(0));
      const url = URL.createObjectURL(new Blob([bin], { type: 'application/gzip' }));
      const a = document.createElement('a');
      a.href = url; a.download = r.name; a.click();
      setTimeout(() => URL.revokeObjectURL(url), 5000);
    } catch (e) { showToast(msg(e)); }
    finally { setBusy(''); }
  }

  async function restore(f: File) {
    if (f.size > 3 * 1024 * 1024) { showToast('That file is too big to be a router backup.'); return; }
    if (!await ask(`Restore ${f.name}?`, 'Every setting is replaced by the ones in this file, and the router restarts. Anything changed since the backup is lost. If the backup is from another router, this one may not come back the same.', 'Restore and restart')) return;
    setBusy('restore');
    try {
      const buf = new Uint8Array(await f.arrayBuffer());
      let s = '';
      for (let i = 0; i < buf.length; i += 0x8000) s += String.fromCharCode(...buf.subarray(i, i + 0x8000));
      await post('restore', { b64: btoa(s) });
      showToast('Restoring. The router restarts in a moment.');
    } catch (e) { showToast(msg(e)); }
    finally { setBusy(''); if (file.current) file.current.value = ''; }
  }

  return (
    <section class="panel" aria-labelledby="bk-h">
      <div class="panel-head"><h2 id="bk-h">Backup</h2></div>
      <div class="panel-body form">
        <p class="muted">All the router’s settings in one file: WiFi, internet, devices, Doorman. Keep it somewhere safe; it has your passwords in it.</p>
        {can ? (
          <div class="actions-row">
            <button class="btn quiet small" disabled={!!busy} onClick={() => void download()}><DownloadSimple size={15} />{busy === 'backup' ? 'Making…' : 'Download backup'}</button>
            <button class="btn danger small" disabled={!!busy} onClick={() => file.current?.click()}><UploadSimple size={15} />{busy === 'restore' ? 'Sending…' : 'Restore'}</button>
            <input ref={file} type="file" accept=".tar.gz,.tgz,application/gzip" class="sr" tabIndex={-1} aria-hidden="true"
              onChange={(e) => { const f = (e.target as HTMLInputElement).files?.[0]; if (f) void restore(f); }} />
          </div>
        ) : <p class="faint">Only admins can make or restore backups.</p>}
      </div>
    </section>
  );
}

function Schedules() {
  const sc = useShared<Schedules>('schedules', () => get<Schedules>('schedules'), 60000);
  const can = canChange.value;
  const [adding, setAdding] = useState(false);
  const [action, setAction] = useState('reboot');
  const [time, setTime] = useState('04:00');
  const [set, setSet] = useState('1234567');
  const [busy, setBusy] = useState(false);

  async function act(name: string, body: object, done?: string) {
    setBusy(true);
    try { await post(name, body); await refreshShared('schedules'); if (done) showToast(done); return true; }
    catch (e) { showToast(msg(e)); return false; }
    finally { setBusy(false); }
  }
  const toggle = (n: number) => setSet((s) => (s.includes('' + n) ? s.replace('' + n, '') : s + n).split('').sort().join(''));

  return (
    <section class="panel" aria-labelledby="sc-h">
      <div class="panel-head">
        <h2 id="sc-h"><CalendarBlank size={17} class="h-icon" />Schedules</h2>
        {can && !adding && <button class="right btn quiet small" onClick={() => setAdding(true)}><Plus size={15} />Add</button>}
      </div>
      {!sc.data ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '40px' }} /></div> : (
        <>
          {sc.data.schedules.length === 0 && !adding && <p class="panel-body muted">Nothing scheduled. For example: restart every Sunday at 04:30, or guest WiFi off at night.</p>}
          <div class="rows">
            {sc.data.schedules.map((s) => (
              <div class="row">
                <span class="text"><span class="title">{s.title}</span><span class="sub num">{s.time}, {dayWords(s.days)}</span></span>
                {can && <button class="icon-btn" aria-label={`Delete “${s.title}” at ${s.time}`} title="Delete" disabled={busy} onClick={() => void act('schedule_del', { id: s.id }, 'Schedule deleted.')}><Trash size={17} /></button>}
                <Switch on={s.enabled} disabled={!can || busy} label={`${s.title} at ${s.time} ${s.enabled ? 'on' : 'off'}`} onChange={(on) => void act('schedule_set', { id: s.id, enabled: on })} />
              </div>
            ))}
          </div>
          {adding && (
            <form class="panel-body form" onSubmit={async (e) => {
              e.preventDefault();
              if (set && await act('schedule_add', { action, time, days: set }, 'Schedule added.')) setAdding(false);
            }}>
              <div class="two">
                <div class="field"><label for="sc-a">Do this</label>
                  <select id="sc-a" class="input" value={action} onChange={(e) => setAction((e.target as HTMLSelectElement).value)}>
                    {Object.entries(sc.data.actions).map(([k, t]) => <option value={k}>{t}</option>)}
                  </select>
                </div>
                <div class="field"><label for="sc-t">At</label><input id="sc-t" class="input num" type="time" value={time} onInput={(e) => setTime((e.target as HTMLInputElement).value)} /></div>
              </div>
              <div class="field">
                <span class="label" id="sc-d">On</span>
                <div class="days" role="group" aria-labelledby="sc-d">
                  {DAYS.map((n, k) => <button type="button" class="chip" aria-pressed={set.includes('' + (k + 1))} onClick={() => toggle(k + 1)}>{n}</button>)}
                </div>
                {!set && <p class="error-text">Pick at least one day.</p>}
              </div>
              <div class="actions-row">
                <button class="btn small" disabled={busy || !set}>Add</button>
                <button type="button" class="btn quiet small" onClick={() => setAdding(false)}>Cancel</button>
              </div>
            </form>
          )}
        </>
      )}
    </section>
  );
}
