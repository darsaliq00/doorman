import { useState } from 'preact/hooks';
import { Check, X, Clock, WarningCircle, ArrowRight } from '@phosphor-icons/react';
import { post, label, ApiError, type Device } from '../api';
import { canChange, routerName } from '../state';
import { duration, bytes, ago } from '../format';
import { Shell } from '../Shell';
import { showToast } from '../ui/toast';
import { useDevices, useSpeed, useNetMap, deviceIcon } from '../devices';
import { NetMap } from '../map/NetMap';
import { go } from '../route';
import { useInfo } from './MapPage';

function DevIcon({ d }: { d: Device }) {
  const I = deviceIcon(d);
  return <span class={'dev-icon' + (d.state === 'pending' ? ' waiting' : '')}><I size={18} /></span>;
}

function Skel({ w, h = 14 }: { w: number | string; h?: number }) {
  return <span class="skel" style={{ width: typeof w === 'number' ? `${w}px` : w, height: `${h}px` }} />;
}

export function Home() {
  const info = useInfo();
  const list = useDevices();
  const speed = useSpeed();
  const netmap = useNetMap();
  const [busy, setBusy] = useState<string | null>(null);

  const devices = list.data?.devices ?? [];
  const online = devices.filter((d) => d.online).length;
  const waiting = devices.filter((d) => d.state === 'pending');
  const i = info.data;
  const up = i?.wan.up;

  async function decide(d: Device, action: 'approve' | 'block') {
    setBusy(d.mac);
    try {
      await post(action, { mac: d.mac });
      showToast(`${label(d)} ${action === 'approve' ? 'can use the internet now' : 'is blocked'}.`);
      await list.refresh();
    } catch (e) {
      showToast(e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
    } finally {
      setBusy(null);
    }
  }

  const chip = i == null ? null
    : up ? <span class="state-chip">Internet is up</span>
    : <span class="state-chip bad">No internet</span>;

  return (
    <Shell title="Home" waiting={waiting.length} right={chip}>
      {(info.error && !i) || (list.error && !list.data) ? (
        <div class="panel empty" role="alert">
          <WarningCircle size={24} />
          <h3>Can’t load from the router</h3>
          <p>{info.error ?? list.error}</p>
          <button class="btn quiet small" onClick={() => { void info.refresh(); void list.refresh(); }}>Try again</button>
        </div>
      ) : (
        <div class="home">
          <div style={{ display: 'grid', gap: '20px' }}>
            <section class="panel" aria-label="Router status">
              <div class="vitals">
                <div class="vital">
                  <span class="k">Devices online</span>
                  <span class="v num">{list.data ? online : <Skel w={36} h={26} />}</span>
                  {list.data && <span class="of num">of {devices.length} known</span>}
                </div>
                <div class="vital">
                  <span class="k">Router on for</span>
                  <span class="v num">{i ? duration(i.uptime) : <Skel w={80} h={26} />}</span>
                </div>
                <div class="vital">
                  <span class="k">Memory free</span>
                  <span class="v num">{i ? bytes(i.memory.available) : <Skel w={70} h={26} />}</span>
                  {i && <span class="of num">of {bytes(i.memory.total)}</span>}
                </div>
                <div class="vital">
                  <span class="k">Temperature</span>
                  <span class="v num">{i ? (i.temperature != null ? <>{Math.round(i.temperature)}<small>°C</small></> : <span class="faint">n/a</span>) : <Skel w={50} h={26} />}</span>
                </div>
              </div>
              <dl class="facts-list">
                <dt>Model</dt><dd>{i ? i.model || 'Unknown' : <Skel w="40%" />}</dd>
                <dt>Firmware</dt><dd>{i ? i.firmware : <Skel w="60%" />}</dd>
                <dt>Internet</dt>
                <dd>{i ? (up ? <><span class="mono">{i.wan.ip}</span> <span class="faint">over {i.wan.proto?.toUpperCase()}, up {duration(i.wan.uptime ?? 0)}</span></> : <span style={{ color: 'var(--bad)' }}>Not connected</span>) : <Skel w="50%" />}</dd>
                <dt>Home network</dt><dd>{i ? <span class="mono">{i.lan_ip}</span> : <Skel w={110} />}</dd>
                {i?.tailscale_ip ? <><dt>Tailnet</dt><dd><span class="mono">{i.tailscale_ip}</span></dd></> : null}
              </dl>
            </section>

            <section class="panel" aria-labelledby="map-h">
              <div class="panel-head">
                <h2 id="map-h">Your network</h2>
                <a class="right link-arrow" href="#/map">Full map<ArrowRight size={14} weight="bold" /></a>
              </div>
              <div class="map-card">
                {list.data && netmap.data != null
                  ? <NetMap devices={devices} map={netmap.data || null} rates={speed.data?.bps ?? {}} up={up ?? true}
                      routerName={routerName.value || 'Router'} onDevice={(mac) => go('devices', mac)} onMore={() => go('devices')} />
                  : <span class="skel" style={{ width: '100%', height: '100%' }} />}
              </div>
            </section>
          </div>

          <section class="panel" aria-labelledby="waiting-h">
            <div class="panel-head">
              <h2 id="waiting-h">Waiting for approval</h2>
              {list.data && !list.data.enforce ? <span class="right faint" style={{ fontSize: '12.5px' }}>Protection is off</span> : null}
            </div>
            {!list.data ? (
              <div class="rows" style={{ paddingTop: '8px' }}>
                {[0, 1].map(() => <div class="row"><Skel w={34} h={34} /><span class="text"><Skel w="60%" /><br /><Skel w="40%" h={11} /></span></div>)}
              </div>
            ) : waiting.length === 0 ? (
              <div class="empty">
                <Clock size={24} />
                <p>No new devices. When one joins, it waits here with no internet until you approve it.</p>
              </div>
            ) : (
              <div class="rows" style={{ paddingTop: '8px' }}>
                {waiting.map((d) => (
                  <div class="row">
                    <DevIcon d={d} />
                    <span class="text">
                      <span class="title" style={{ display: 'block' }}>{label(d)}</span>
                      <span class="sub"><span class="mono">{d.ip}</span> · joined {ago(d.first_seen)}</span>
                    </span>
                    {canChange.value && (
                      <span class="actions">
                        <button class="btn small" disabled={busy === d.mac} onClick={() => void decide(d, 'approve')} aria-label={`Approve ${label(d)}`}><Check size={15} weight="bold" />Approve</button>
                        <button class="btn danger small" disabled={busy === d.mac} onClick={() => void decide(d, 'block')} aria-label={`Block ${label(d)}`}><X size={15} weight="bold" /></button>
                      </span>
                    )}
                  </div>
                ))}
              </div>
            )}
          </section>
        </div>
      )}
    </Shell>
  );
}
