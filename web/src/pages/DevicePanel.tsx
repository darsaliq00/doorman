import { useEffect, useRef, useState } from 'preact/hooks';
import { X, Check, Prohibit, Pause, Play, PencilSimple, Power, Trash, MoonStars } from '@phosphor-icons/react';
import { get, post, label, ApiError, type Device, type MapLink, type NetMap, type History } from '../api';
import { canChange, me } from '../state';
import { deviceIcon, status, connection, signalWords } from '../devices';
import { refreshShared } from '../live';
import { rate, ago, dateTime, days, bytes, DAYS } from '../format';
import { showToast } from '../ui/toast';
import { UsageChart } from '../ui/UsageChart';

// One device: what it is, where it's connected, what it's using, and what can
// be done with it. A panel beside the list on computers, full screen on phones.
export function DevicePanel({ device: d, link, map, rate: r, onClose }: {
  device: Device; link?: MapLink; map: NetMap | null | undefined; rate?: { down: number; up: number }; onClose: () => void;
}) {
  const [busy, setBusy] = useState(false);
  const [renaming, setRenaming] = useState(false);
  const [name, setName] = useState(d.name);
  const [editSched, setEditSched] = useState(false);
  const [confirmForget, setConfirmForget] = useState(false);
  const [hist, setHist] = useState<History | null>(null);
  const [range, setRange] = useState<'hour' | 'day'>('hour');
  const panel = useRef<HTMLElement>(null);
  const I = deviceIcon(d);
  const st = status(d);
  const can = canChange.value;

  useEffect(() => {
    setRenaming(false); setEditSched(false); setConfirmForget(false); setName(d.name); setHist(null);
    get<History>('history', { mac: d.mac }).then(setHist).catch(() => setHist({ available: false, sites: { allowed: false } }));
    panel.current?.focus();
  }, [d.mac]);

  useEffect(() => {
    const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') onClose(); };
    addEventListener('keydown', onKey);
    return () => removeEventListener('keydown', onKey);
  }, [onClose]);

  async function act(action: string, body: object, done: string) {
    setBusy(true);
    try {
      await post(action, { mac: d.mac, ...body });
      showToast(done);
      await refreshShared('list');
      return true;
    } catch (e) {
      showToast(e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
      return false;
    } finally {
      setBusy(false);
    }
  }

  const nm = label(d);
  const node = link?.via === 'mesh' ? map?.nodes.find((n) => n.mac === link.node) : undefined;

  return (
    <>
      <div class="scrim" onClick={onClose} />
      <aside class="drawer fade-in" ref={panel} tabIndex={-1} aria-label={nm}>
        <header class="drawer-head">
          <span class={'dev-icon big' + (st.key === 'pending' ? ' waiting' : '')}><I size={24} /></span>
          <div class="drawer-title">
            {renaming ? (
              <form class="rename" onSubmit={async (e) => { e.preventDefault(); if (await act('device_set', { name }, 'Name saved.')) setRenaming(false); }}>
                <label class="sr" for="dev-name">Name</label>
                <input id="dev-name" class="input" value={name} maxLength={40} placeholder={d.hostname || 'Name'} autoFocus
                  onInput={(e) => setName((e.target as HTMLInputElement).value)} />
                <button class="btn small" disabled={busy}>Save</button>
                <button type="button" class="btn quiet small" onClick={() => { setRenaming(false); setName(d.name); }}>Cancel</button>
              </form>
            ) : (
              <h2>{nm}{can && <button class="icon-btn inline" aria-label="Rename" title="Rename" onClick={() => setRenaming(true)}><PencilSimple size={16} /></button>}</h2>
            )}
            <span class={'badge ' + st.tone}>{st.label}</span>
          </div>
          <button class="icon-btn" aria-label="Close" onClick={onClose}><X size={20} /></button>
        </header>

        <div class="drawer-body">
          {can && (
            <div class="actions-row">
              {d.state !== 'approved' && <button class="btn" disabled={busy} onClick={() => void act('approve', {}, `${nm} can use the internet now.`)}><Check size={16} weight="bold" />Approve</button>}
              {d.state === 'approved' && (
                d.paused
                  ? <button class="btn" disabled={busy} onClick={() => void act('device_set', { paused: false }, `${nm} has internet again.`)}><Play size={16} weight="fill" />Resume internet</button>
                  : <button class="btn quiet" disabled={busy} onClick={() => void act('device_set', { paused: true }, `${nm} is paused.`)}><Pause size={16} weight="fill" />Pause internet</button>
              )}
              {d.state !== 'blocked' && <button class="btn danger" disabled={busy} onClick={() => void act('block', {}, `${nm} is blocked.`)}><Prohibit size={16} />Block</button>}
              {!d.online && <button class="btn quiet" disabled={busy} onClick={() => void act('wake', {}, `Sent a wake-up to ${nm}.`)}><Power size={16} />Wake</button>}
            </div>
          )}

          <section class="drawer-section">
            <div class="live">
              <div><span class="k">Download now</span><span class="v num down">{r ? rate(r.down) : '0 bit/s'}</span></div>
              <div><span class="k">Upload now</span><span class="v num up">{r ? rate(r.up) : '0 bit/s'}</span></div>
            </div>
          </section>

          <section class="drawer-section">
            <dl class="facts-list compact">
              <dt>IP address</dt><dd class="mono">{d.ip || 'None yet'}</dd>
              <dt>MAC address</dt><dd class="mono">{d.mac}</dd>
              {d.hostname && d.name ? <><dt>Calls itself</dt><dd class="mono">{d.hostname}</dd></> : null}
              <dt>Connected</dt>
              <dd>{d.online ? (connection(link, map) || 'Yes') : 'Not now'}{link?.signal != null ? <span class="faint">, {signalWords(link.signal)} ({link.signal} dBm)</span> : null}{node && !node.linked ? <span class="error-text"> (mesh router not linked)</span> : null}</dd>
              <dt>Last seen</dt><dd>{d.online ? 'Now' : d.last_seen ? dateTime(d.last_seen) : 'Never'}</dd>
              <dt>First seen</dt><dd>{d.first_seen ? `${dateTime(d.first_seen)} (${ago(d.first_seen)})` : 'Unknown'}</dd>
              {d.vpn_name ? <><dt>Internet through</dt><dd>VPN: {d.vpn_name}</dd></> : null}
              {d.limit ? <><dt>Monthly limit</dt><dd>{bytes(d.limit.mb * 1048576)}, then {d.limit.action === 'pause' ? 'pause' : 'alert'}</dd></> : null}
              {d.day_limit ? <><dt>Daily limit</dt><dd>{bytes(d.day_limit.mb * 1048576)}, then {d.day_limit.action === 'pause' ? 'pause' : 'alert'}</dd></> : null}
            </dl>
          </section>

          <section class="drawer-section">
            <div class="section-head">
              <h3><MoonStars size={17} />Bedtime</h3>
              {can && !editSched && <button class="btn quiet small" onClick={() => setEditSched(true)}>{d.schedule ? 'Change' : 'Set bedtime'}</button>}
            </div>
            {editSched ? (
              <Bedtime device={d} busy={busy} onCancel={() => setEditSched(false)}
                onSave={async (schedule) => { if (await act('device_set', { schedule }, schedule ? 'Bedtime saved.' : 'Bedtime removed.')) setEditSched(false); }} />
            ) : d.schedule ? (
              <p>No internet from <b class="num">{d.schedule.from}</b> to <b class="num">{d.schedule.to}</b>. {days(d.schedule.days)}.{d.paused_now && !d.paused ? ' It’s bedtime now.' : ''}</p>
            ) : (
              <p class="muted">No bedtime. The internet is on all day.</p>
            )}
          </section>

          <section class="drawer-section">
            <div class="section-head">
              <h3>Data used</h3>
              {hist?.available && (
                <div class="segmented small" role="group" aria-label="Period">
                  <button aria-pressed={range === 'hour'} onClick={() => setRange('hour')}>24 hours</button>
                  <button aria-pressed={range === 'day'} onClick={() => setRange('day')}>30 days</button>
                </div>
              )}
            </div>
            {!hist ? <span class="skel" style={{ width: '100%', height: '150px' }} />
              : hist.available ? <UsageChart data={(range === 'hour' ? hist.hours : hist.days) ?? []} unit={range} />
              : <p class="muted">{hist.small ? 'Graphs are off on this router to save memory (small-router mode).' : 'Graphs need nlbwmon on the router. Install it from the Store in the phone app.'}</p>}
          </section>

          {hist?.sites.allowed && (
            <section class="drawer-section">
              <h3>Top sites this week</h3>
              {hist.sites.on && hist.sites.week?.length ? (
                <ol class="sites">
                  {hist.sites.week.slice(0, 8).map((s) => (
                    <li><span class="mono">{s.name}</span><span class="num muted">{bytes(s.down + s.up)}</span></li>
                  ))}
                </ol>
              ) : (
                <p class="muted">{hist.sites.on ? 'Nothing yet this week.' : 'Top sites are off. The owner can turn them on in the phone app, under Devices, Data use.'}</p>
              )}
            </section>
          )}

          {can && (
            <section class="drawer-section danger-zone">
              {confirmForget ? (
                <div class="confirm" role="alert">
                  <p><b>Forget {nm}?</b> Its name, bedtime and history go. If it connects again it’s a new device{d.state === 'approved' ? ' and waits for approval when protection is on' : ''}.</p>
                  <div class="actions-row">
                    <button class="btn danger" disabled={busy} onClick={async () => { if (await act('forget', {}, `${nm} forgotten.`)) onClose(); }}>Forget</button>
                    <button class="btn quiet" onClick={() => setConfirmForget(false)}>Keep</button>
                  </div>
                </div>
              ) : (
                <button class="btn danger small" onClick={() => setConfirmForget(true)}><Trash size={15} />Forget this device</button>
              )}
            </section>
          )}
          {me.value?.role === 'viewer' && <p class="faint drawer-note">You can look but not change things. Ask the owner if you need to.</p>}
        </div>
      </aside>
    </>
  );
}

function Bedtime({ device: d, busy, onSave, onCancel }: {
  device: Device; busy: boolean; onSave: (s: { from: string; to: string; days: string } | null) => void; onCancel: () => void;
}) {
  const [from, setFrom] = useState(d.schedule?.from ?? '23:00');
  const [to, setTo] = useState(d.schedule?.to ?? '07:00');
  const [set, setSet] = useState(d.schedule?.days ?? '1234567');
  const toggle = (n: number) => setSet((s) => (s.includes('' + n) ? s.replace('' + n, '') : s + n).split('').sort().join(''));
  const ok = from !== to && set.length > 0;
  return (
    <form class="bedtime" onSubmit={(e) => { e.preventDefault(); if (ok) onSave({ from, to, days: set }); }}>
      <div class="two">
        <div class="field"><label for="bt-from">Internet off at</label><input id="bt-from" class="input num" type="time" value={from} onInput={(e) => setFrom((e.target as HTMLInputElement).value)} /></div>
        <div class="field"><label for="bt-to">Back on at</label><input id="bt-to" class="input num" type="time" value={to} onInput={(e) => setTo((e.target as HTMLInputElement).value)} /></div>
      </div>
      <div class="field">
        <span class="label" id="bt-days">On these nights</span>
        <div class="days" role="group" aria-labelledby="bt-days">
          {DAYS.map((n, i) => <button type="button" class="chip" aria-pressed={set.includes('' + (i + 1))} onClick={() => toggle(i + 1)}>{n}</button>)}
        </div>
        {from === to && <p class="error-text">Pick two different times.</p>}
        {!set && <p class="error-text">Pick at least one night.</p>}
      </div>
      <div class="actions-row">
        <button class="btn small" disabled={busy || !ok}>Save bedtime</button>
        <button type="button" class="btn quiet small" onClick={onCancel}>Cancel</button>
        {d.schedule && <button type="button" class="btn danger small push" disabled={busy} onClick={() => onSave(null)}>Remove</button>}
      </div>
    </form>
  );
}
