import { useState } from 'preact/hooks';
import { Globe, WarningCircle, Gauge, Waves, ArrowsClockwise, PencilSimple, Plugs } from '@phosphor-icons/react';
import { get, post, ApiError, type Internet, type Failover, type Bloat, type Sqm, type SpeedTest } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { canChange } from '../state';
import { change } from '../change';
import { showToast } from '../ui/toast';
import { Switch } from '../ui/Switch';
import { ask } from '../ui/ask';
import { duration, rate, dateTime } from '../format';

const useInternet = () => useShared<Internet>('internet', () => get<Internet>('internet'), 15000);
/** false on a router whose Doorman has no backup internet; null until loaded. */
const useFailover = () => useShared<Failover | false>('failover', async () => { try { return await get<Failover>('failover'); } catch { return false; } }, 15000);
const useBloat = () => useShared<Bloat>('bloat', () => get<Bloat>('bloat'), 60000);

const PROTO: Record<string, string> = { dhcp: 'Automatic (DHCP)', pppoe: 'PPPoE', static: 'Fixed address', dhcpv6: 'Automatic (IPv6)' };
const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');

export function InternetPage() {
  const net = useInternet();
  const n = net.data;
  return (
    <Shell title="Internet" right={n ? <span class={'state-chip' + (n.online ? '' : ' bad')}>{n.online ? 'Online' : 'No internet'}</span> : null}>
      {net.error && !n ? (
        <div class="panel empty" role="alert">
          <WarningCircle size={24} />
          <h3>Can’t load the internet settings</h3>
          <p>{net.error}</p>
          <button class="btn quiet small" onClick={() => void net.refresh()}>Try again</button>
        </div>
      ) : (
        <div class="split">
          <div class="stack">
            <Connection n={n} />
            {n?.mode.mode !== 'ap' && <Backup />}
          </div>
          <div class="stack">
            <SpeedTestPanel />
            <BloatPanel />
          </div>
        </div>
      )}
    </Shell>
  );
}

function Connection({ n }: { n: Internet | null }) {
  const [edit, setEdit] = useState(false);
  const w = n?.wan;
  const dns = Array.isArray(w?.dns) ? w!.dns.join(', ') : w?.dns;
  return (
    <section class="panel" aria-labelledby="conn-h">
      <div class="panel-head">
        <h2 id="conn-h">Connection</h2>
        {canChange.value && n?.mode.mode !== 'ap' && w && !edit && <button class="right btn quiet small" onClick={() => setEdit(true)}><PencilSimple size={15} />Change</button>}
      </div>
      {!n ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '120px' }} /></div>
        : n.mode.mode === 'ap' ? (
          <div class="panel-body"><p>This router is an access point: the main router handles the internet. Change it back to a router in the phone app (Router, Mode).</p></div>
        ) : edit && w ? <WanForm w={w} onDone={() => setEdit(false)} /> : (
          <>
            <div class="conn-hero">
              <span class={'big-icon' + (n.online ? ' ok' : ' bad')}><Globe size={26} /></span>
              <div>
                <div class="conn-state">{n.online ? 'Connected to the internet' : w?.up ? 'Connected, but the internet doesn’t answer' : 'Not connected'}</div>
                <div class="muted">
                  {n.how === 'wifi' ? `Over WiFi${n.wifi.ssid ? ` from “${n.wifi.ssid}”` : ''}` : `${PROTO[w?.proto ?? ''] ?? w?.proto ?? 'Cable'}${w?.device ? ` on ${w.device}` : ''}`}
                  {w?.up && w.uptime ? `, up for ${duration(w.uptime)}` : ''}
                </div>
              </div>
            </div>
            <dl class="facts-list">
              {n.how === 'wifi' ? <>
                <dt>Address</dt><dd class="mono">{n.wifi.address || '-'}</dd>
                <dt>Gateway</dt><dd class="mono">{n.wifi.gateway || '-'}</dd>
              </> : <>
                <dt>Address</dt><dd class="mono">{w?.address || w?.ipaddr || '-'}</dd>
                <dt>Gateway</dt><dd class="mono">{w?.via || w?.gateway || '-'}</dd>
                {w?.proto === 'pppoe' && <><dt>PPPoE user</dt><dd class="mono">{w.username || '-'}</dd></>}
                <dt>DNS</dt><dd>{dns ? <span class="mono">{dns}</span> : <span class="faint">From the provider</span>}</dd>
              </>}
            </dl>
          </>
        )}
    </section>
  );
}

function WanForm({ w, onDone }: { w: NonNullable<Internet['wan']>; onDone: () => void }) {
  const start = (['dhcp', 'pppoe', 'static'].includes(w.proto) ? w.proto : 'dhcp') as 'dhcp' | 'pppoe' | 'static';
  const [proto, setProto] = useState(start);
  const [user, setUser] = useState(w.username ?? '');
  const [pass, setPass] = useState('');
  const [ip, setIp] = useState(w.proto === 'static' ? w.ipaddr ?? '' : '');
  const [mask, setMask] = useState(w.proto === 'static' ? w.netmask || '255.255.255.0' : '255.255.255.0');
  const [gw, setGw] = useState(w.proto === 'static' ? w.gateway ?? '' : '');
  const [dns, setDns] = useState(Array.isArray(w.dns) ? w.dns.join(' ') : w.dns ?? '');
  const [busy, setBusy] = useState(false);
  const keepPass = proto === 'pppoe' && w.proto === 'pppoe' && w.has_password;

  async function save(e: Event) {
    e.preventDefault();
    const set: Record<string, string> = { proto, dns };
    if (proto === 'pppoe') { set.username = user; if (pass) set.password = pass; }
    if (proto === 'static') Object.assign(set, { ipaddr: ip, netmask: mask, gateway: gw });
    if (!await ask('Change the internet connection?', 'The internet drops for a moment while the router reconnects. If it can’t get back online and this page can’t reach the router, the old settings come back by themselves after 90 seconds.', 'Change it', false)) return;
    setBusy(true);
    try { await change('wan_set', { set }, 'the internet connection'); showToast('Internet connection saved.'); onDone(); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(false); void refreshShared('internet'); }
  }

  return (
    <form class="panel-body form" onSubmit={save}>
      <div class="segmented" role="group" aria-label="Connection type">
        {(['dhcp', 'pppoe', 'static'] as const).map((p) => <button type="button" aria-pressed={proto === p} onClick={() => setProto(p)}>{{ dhcp: 'Automatic', pppoe: 'PPPoE', static: 'Fixed address' }[p]}</button>)}
      </div>
      <p class="help">{proto === 'dhcp' ? 'For most cable, fibre and modem connections: the address comes from your provider or modem.'
        : proto === 'pppoe' ? 'For fibre and DSL lines that need a user name and password from your provider.'
        : 'Only if your provider gave you a fixed address, netmask and gateway.'}</p>
      {proto === 'pppoe' && <div class="two">
        <div class="field"><label for="wan-user">User name</label><input id="wan-user" class="input mono" autoComplete="off" spellcheck={false} value={user} onInput={(e) => setUser((e.target as HTMLInputElement).value)} /></div>
        <div class="field"><label for="wan-pass">Password</label><input id="wan-pass" class="input" type="password" autoComplete="new-password" value={pass} placeholder={keepPass ? 'Leave empty to keep it' : ''} onInput={(e) => setPass((e.target as HTMLInputElement).value)} /></div>
      </div>}
      {proto === 'static' && <div class="three">
        <div class="field"><label for="wan-ip">Address</label><input id="wan-ip" class="input mono" inputMode="decimal" value={ip} onInput={(e) => setIp((e.target as HTMLInputElement).value)} /></div>
        <div class="field"><label for="wan-mask">Netmask</label><input id="wan-mask" class="input mono" inputMode="decimal" value={mask} onInput={(e) => setMask((e.target as HTMLInputElement).value)} /></div>
        <div class="field"><label for="wan-gw">Gateway</label><input id="wan-gw" class="input mono" inputMode="decimal" value={gw} onInput={(e) => setGw((e.target as HTMLInputElement).value)} /></div>
      </div>}
      <div class="field">
        <label for="wan-dns">DNS servers</label>
        <input id="wan-dns" class="input mono" spellcheck={false} value={dns} placeholder="Empty: use the provider’s" onInput={(e) => setDns((e.target as HTMLInputElement).value)} />
        <p class="help">Separate with spaces, for example 1.1.1.1 9.9.9.9. With AdGuard on, devices use AdGuard and this is what AdGuard asks.</p>
      </div>
      <div class="actions-row">
        <button class="btn small" disabled={busy}>Save</button>
        <button type="button" class="btn quiet small" onClick={onDone}>Cancel</button>
      </div>
    </form>
  );
}

function Backup() {
  const fo = useFailover();
  const f = fo.data || null;
  const can = canChange.value;
  const [pick, setPick] = useState('');
  const [busy, setBusy] = useState(false);
  if (fo.data === false) return null;
  if (f && !f.supported) return null;
  const ports = f?.candidates.filter((c) => c.kind === 'port') ?? [];
  const chosen = pick || ports.find((p) => p.link)?.device || ports[0]?.device || '';

  async function set(on: boolean) {
    if (!on && !await ask('Turn off backup internet?', 'If the main connection goes down, the router no longer switches over. A port used for the backup goes back to the home network.', 'Turn off')) return;
    setBusy(true);
    try {
      await change('failover_set', { set: on ? { on: true, device: chosen, proto: 'dhcp' } : { on: false } }, 'backup internet');
      showToast(on ? 'Backup internet is on.' : 'Backup internet is off.');
    } catch (e) { showToast(msg(e)); }
    finally { setBusy(false); void refreshShared('failover'); }
  }

  return (
    <section class="panel" aria-labelledby="fo-h">
      <div class="panel-head">
        <h2 id="fo-h">Backup internet</h2>
        {f?.on && <span class="right"><Switch on label="Backup internet on" disabled={!can || busy} onChange={() => void set(false)} /></span>}
      </div>
      {!f ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '80px' }} /></div> : f.on ? (
        <div class="panel-body">
          <dl class="facts-list compact">
            <dt>Now using</dt><dd>{f.active === 'backup' ? <span class="badge wait">Backup</span> : <span class="badge ok">Main connection</span>}{f.since ? <span class="faint"> since {dateTime(f.since)}</span> : null}</dd>
            <dt>Main</dt><dd>{f.main?.ok ? 'Working' : f.main?.up ? 'Connected, no internet' : 'Down'}</dd>
            <dt>Backup</dt><dd>{f.backup ? <>{f.backup.ok ? 'Working' : f.backup.up ? 'Connected, no internet' : 'Down'}{f.backup.device ? <span class="faint"> on {f.backup.device}</span> : null}</> : 'Not found'}</dd>
          </dl>
        </div>
      ) : (
        <div class="panel-body form">
          <p class="muted">Plug a second connection (a phone hotspot box, a 4G/5G router, a second line) into a free port. When the main internet stops answering, the router switches to it, and back when the main returns.</p>
          {can && ports.length > 0 && <>
            <div class="field">
              <label for="fo-port">Plugged into</label>
              <select id="fo-port" class="input" value={chosen} onChange={(e) => setPick((e.target as HTMLSelectElement).value)}>
                {ports.map((p) => <option value={p.device}>{p.device.toUpperCase().replace(/^LAN/, 'LAN ')}{p.link ? ' (cable in)' : ''}</option>)}
              </select>
              <p class="help">The port leaves the home network and gets its address automatically. For PPPoE or a fixed address on the backup, use the phone app.</p>
            </div>
            <div class="actions-row"><button class="btn small" disabled={busy || !chosen} onClick={() => void set(true)}><Plugs size={15} />Turn on backup internet</button></div>
          </>}
          {ports.length === 0 && <p class="faint">No free port to use. Internet over WiFi can be the backup: set that up in the phone app.</p>}
        </div>
      )}
    </section>
  );
}

function SpeedTestPanel() {
  const [res, setRes] = useState<SpeedTest | null>(null);
  const [busy, setBusy] = useState(false);
  const [small, setSmall] = useState(false);
  const can = canChange.value;

  async function runTest(force = false) {
    setBusy(true); setSmall(false);
    try { setRes(await post<SpeedTest>('speedtest', { force })); }
    catch (e) {
      if (e instanceof ApiError && e.data?.small) setSmall(true);
      else showToast(msg(e));
    } finally { setBusy(false); }
  }

  return (
    <section class="panel" aria-labelledby="st-h">
      <div class="panel-head">
        <h2 id="st-h"><Gauge size={17} class="h-icon" />Speed test</h2>
        {can && <button class="right btn quiet small" disabled={busy} onClick={() => void runTest()}>{busy ? 'Testing…' : res ? <><ArrowsClockwise size={15} />Again</> : 'Run'}</button>}
      </div>
      <div class="panel-body">
        {busy ? (
          <div class="testing" role="status"><span class="bar-run" /><p class="muted">Downloading and uploading from the router. Takes up to a minute; the internet may feel slow meanwhile.</p></div>
        ) : small ? (
          <div class="form">
            <p>This router runs in small-router mode: its processor can’t move data as fast as the line, so the test would show less than you really get.</p>
            <div class="actions-row"><button class="btn quiet small" onClick={() => void runTest(true)}>Test anyway</button></div>
          </div>
        ) : res ? (
          <div class="readings">
            <div><span class="k">Download</span><span class="v num down">{res.down_bps != null ? rate(res.down_bps) : '-'}</span></div>
            <div><span class="k">Upload</span><span class="v num up">{res.up_bps != null ? rate(res.up_bps) : res.upload_needs ? 'Needs curl' : '-'}</span></div>
            <div><span class="k">Ping</span><span class="v num">{res.ping_ms != null ? `${Math.round(res.ping_ms)} ms` : '-'}</span>{res.loss ? <span class="of">{res.loss}% lost</span> : null}</div>
          </div>
        ) : (
          <p class="muted">Measured from the router itself, so WiFi doesn’t slow it down. {can ? '' : 'Only admins can start it.'}</p>
        )}
      </div>
    </section>
  );
}

const GRADE_TONE: Record<string, string> = { 'A+': 'ok', A: 'ok', B: 'ok', C: 'wait', D: 'bad', F: 'bad' };

function BloatPanel() {
  const bl = useBloat();
  const b = bl.data;
  const can = canChange.value;
  const [busy, setBusy] = useState(false);
  const [small, setSmall] = useState(false);

  async function runTest(force = false) {
    setBusy(true); setSmall(false);
    try { await post('bloat_test', { force }); await bl.refresh(); }
    catch (e) {
      if (e instanceof ApiError && e.data?.small) setSmall(true);
      else showToast(msg(e));
    } finally { setBusy(false); }
  }

  const side = (name: string, s: Bloat['down']) => s && (
    <div><span class="k">{name}</span><span class="v num">+{Math.round(s.increase_ms)} ms</span><span class={'badge ' + (GRADE_TONE[s.grade] ?? 'muted')}>{s.grade}</span></div>
  );

  return (
    <section class="panel" aria-labelledby="bb-h">
      <div class="panel-head">
        <h2 id="bb-h"><Waves size={17} class="h-icon" />Lag under load</h2>
        {can && <button class="right btn quiet small" disabled={busy} onClick={() => void runTest()}>{busy ? 'Testing…' : 'Test'}</button>}
      </div>
      <div class="panel-body form">
        <p class="muted">How much slower games and calls get while someone downloads (bufferbloat). SQM below keeps it low.</p>
        {busy ? <div class="testing" role="status"><span class="bar-run" /><p class="muted">Loading the line and timing pings. About 30 seconds.</p></div>
          : small ? <>
            <p>Off in small-router mode: the router’s processor would distort the result.</p>
            <div class="actions-row"><button class="btn quiet small" onClick={() => void runTest(true)}>Test anyway</button></div>
          </>
          : !b ? <span class="skel" style={{ width: '100%', height: '60px' }} />
          : b.none ? <p class="faint">Not tested yet.</p>
          : <>
            <div class="grade-row">
              <span class={'grade ' + (GRADE_TONE[b.grade ?? ''] ?? 'muted')}>{b.grade}</span>
              <div class="readings small">
                <div><span class="k">Idle ping</span><span class="v num">{Math.round(b.idle_ms ?? 0)} ms</span></div>
                {side('While downloading', b.down)}
                {side('While uploading', b.up)}
              </div>
            </div>
            <p class="faint">Tested {b.time ? dateTime(b.time) : ''}.{b.note ? ' ' + b.note : ''}</p>
          </>}
        {b && <SqmBox sqm={b.sqm} suggest={b.suggest ?? null} />}
      </div>
    </section>
  );
}

function SqmBox({ sqm, suggest }: { sqm: Sqm; suggest: Bloat['suggest'] }) {
  const can = canChange.value;
  const [edit, setEdit] = useState(false);
  const [down, setDown] = useState(String(Math.round((sqm.download ?? 0) / 1000) || ''));
  const [up, setUp] = useState(String(Math.round((sqm.upload ?? 0) / 1000) || ''));
  const [busy, setBusy] = useState(false);
  const on = !!(sqm.configured && sqm.enabled);

  async function save(body: { enabled: boolean; download?: number; upload?: number }, done: string) {
    setBusy(true);
    try { await change('sqm_set', body, 'SQM'); showToast(done); setEdit(false); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(false); void refreshShared('bloat'); }
  }

  if (!sqm.installed) return <div class="subbox"><h3>SQM</h3><p class="muted">Not installed. Install sqm-scripts from the Store in the phone app.</p></div>;
  const dn = Math.round(+down * 1000), un = Math.round(+up * 1000);
  const bad = !(dn > 0 && un > 0);

  return (
    <div class="subbox">
      <div class="section-head">
        <h3>SQM</h3>
        <Switch on={on} disabled={!can || busy} label={`SQM ${on ? 'on' : 'off'}`} onChange={(v) => {
          if (v && !(sqm.download && sqm.upload)) { setEdit(true); return; }
          void save({ enabled: v, download: sqm.download, upload: sqm.upload }, v ? 'SQM is on.' : 'SQM is off.');
        }} />
      </div>
      {on && !edit && <p class="num">Shaping to <b>{rate((sqm.download ?? 0) * 1000)}</b> down and <b>{rate((sqm.upload ?? 0) * 1000)}</b> up{sqm.running === false ? <span class="error-text">, but it isn’t running</span> : null}. {can && <button class="link-btn" onClick={() => setEdit(true)}>Change</button>}</p>}
      {!on && !edit && <p class="muted">Off. Turn it on with speeds a little below what your line really gets.</p>}
      {suggest && on && !edit && (
        <div class="tip">
          <p>{suggest.why}</p>
          {can && <button class="btn quiet small" disabled={busy} onClick={() => void save({ enabled: true, download: suggest.download, upload: suggest.upload }, 'SQM speeds lowered.')}>Use {rate(suggest.download * 1000)} / {rate(suggest.upload * 1000)}</button>}
        </div>
      )}
      {edit && (
        <form class="form" onSubmit={(e) => { e.preventDefault(); if (!bad) void save({ enabled: true, download: dn, upload: un }, 'SQM saved.'); }}>
          <div class="two">
            <div class="field"><label for="sqm-d">Download, Mbit/s</label><input id="sqm-d" class="input num" inputMode="decimal" value={down} onInput={(e) => setDown((e.target as HTMLInputElement).value)} /></div>
            <div class="field"><label for="sqm-u">Upload, Mbit/s</label><input id="sqm-u" class="input num" inputMode="decimal" value={up} onInput={(e) => setUp((e.target as HTMLInputElement).value)} /></div>
          </div>
          <p class="help">About 85 to 90% of the speed test result works well. Too high and lag comes back; too low and you lose speed.</p>
          <div class="actions-row">
            <button class="btn small" disabled={busy || bad}>Save and turn on</button>
            <button type="button" class="btn quiet small" onClick={() => setEdit(false)}>Cancel</button>
          </div>
        </form>
      )}
    </div>
  );
}
