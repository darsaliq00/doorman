import { useState } from 'preact/hooks';
import { WifiHigh, WifiSlash, QrCode, PencilSimple, Eye, EyeSlash, Copy, UsersThree, WarningCircle, Broadcast } from '@phosphor-icons/react';
import { get, ApiError, type WifiData, type WifiNet, type Radio } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { canChange } from '../state';
import { change } from '../change';
import { showToast } from '../ui/toast';
import { Switch } from '../ui/Switch';
import { Qr, wifiQr } from '../ui/Qr';
import { ask } from '../ui/ask';

const useWifi = () => useShared<WifiData>('wifi', () => get<WifiData>('wifi'), 15000);

const BAND = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' } as Record<string, string>;
const SECURITY: Record<string, string> = {
  'sae-mixed': 'WPA2/WPA3', sae: 'WPA3', psk2: 'WPA2', 'psk-mixed': 'WPA/WPA2', psk: 'WPA', none: 'Open, no password', owe: 'Open, encrypted',
};

async function run(action: string, body: object, what: string, done: string) {
  try {
    await change(action, body, what);
    showToast(done);
    await Promise.all([refreshShared('wifi'), refreshShared('wifi-reveal')]);
    return true;
  } catch (e) {
    showToast(e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
    await refreshShared('wifi');
    return false;
  }
}

export function Wifi() {
  const wifi = useWifi();
  const w = wifi.data;
  const bandOf = (n: WifiNet) => BAND[w?.radios.find((r) => r.id === n.radio)?.band ?? ''] ?? '';
  const mine = (w?.networks ?? []).filter((n) => !n.guest);

  return (
    <Shell title="WiFi">
      {wifi.error && !w ? (
        <div class="panel empty" role="alert">
          <WarningCircle size={24} />
          <h3>Can’t load the WiFi settings</h3>
          <p>{wifi.error}</p>
          <button class="btn quiet small" onClick={() => void wifi.refresh()}>Try again</button>
        </div>
      ) : (
        <div class="split">
          <div class="stack">
            <section class="panel" aria-labelledby="nets-h">
              <div class="panel-head"><h2 id="nets-h">Your WiFi</h2></div>
              {!w ? <Skeleton rows={2} /> : mine.length === 0 ? (
                <div class="empty"><WifiSlash size={24} /><p>This router has no WiFi networks.</p></div>
              ) : (
                <div class="rows">{mine.map((n) => <Network n={n} band={bandOf(n)} />)}</div>
              )}
              <p class="panel-foot">Changes reload the WiFi: devices drop off for a few seconds and join again by themselves. After renaming a network or changing its password, devices need the new one.</p>
            </section>

            <section class="panel" aria-labelledby="radios-h">
              <div class="panel-head"><h2 id="radios-h">Radios</h2></div>
              {!w ? <Skeleton rows={2} /> : <div class="rows">{w.radios.map((r) => <RadioRow r={r} nets={w.networks.filter((n) => n.radio === r.id && n.enabled).length} />)}</div>}
            </section>
          </div>

          <Guest w={w} />
        </div>
      )}
    </Shell>
  );
}

function Skeleton({ rows }: { rows: number }) {
  return <div class="rows">{Array.from({ length: rows }, () => <div class="row"><span class="skel" style={{ width: '34px', height: '34px' }} /><span class="text"><span class="skel" style={{ width: '50%', height: '14px' }} /></span></div>)}</div>;
}

function Network({ n, band }: { n: WifiNet; band: string }) {
  const [open, setOpen] = useState<null | 'edit' | 'share'>(null);
  const [busy, setBusy] = useState(false);
  const can = canChange.value;
  const devices = n.clients.length;

  return (
    <div class="row-block">
      <div class="row">
        <span class={'dev-icon' + (n.enabled ? '' : ' off')}>{n.enabled ? <WifiHigh size={18} /> : <WifiSlash size={18} />}</span>
        <span class="text">
          <span class="title">{n.ssid || 'No name'}{n.hidden && <span class="badge muted inline-badge">Hidden</span>}</span>
          <span class="sub">{band}, {SECURITY[n.encryption] ?? n.encryption}{n.enabled ? `, ${devices} ${devices === 1 ? 'device' : 'devices'}` : ', off'}</span>
        </span>
        <span class="actions">
          {can && <button class="icon-btn" aria-label={`Share ${n.ssid}`} title="Password and QR code" aria-pressed={open === 'share'} onClick={() => setOpen(open === 'share' ? null : 'share')}><QrCode size={18} /></button>}
          {can && <button class="icon-btn" aria-label={`Edit ${n.ssid}`} title="Edit" aria-pressed={open === 'edit'} onClick={() => setOpen(open === 'edit' ? null : 'edit')}><PencilSimple size={18} /></button>}
          <Switch on={n.enabled} disabled={!can || busy} label={`${n.ssid} ${n.enabled ? 'on' : 'off'}`} onChange={async (on) => {
            if (!on && !await ask(`Turn off “${n.ssid}”?`, 'Devices on it lose WiFi. If this computer is on it, the router can’t hear back, so it turns the network on again after 90 seconds.', 'Turn off')) return;
            setBusy(true);
            await run('wifi_set', { id: n.id, enabled: on }, `“${n.ssid}”`, on ? `“${n.ssid}” is on.` : `“${n.ssid}” is off.`);
            setBusy(false);
          }} />
        </span>
      </div>
      {open === 'share' && <Share n={n} />}
      {open === 'edit' && <EditNetwork n={n} onDone={() => setOpen(null)} />}
    </div>
  );
}

/** The password and a QR code, fetched only when asked for (viewers can't). */
function Share({ n }: { n: WifiNet }) {
  const reveal = useShared<WifiData>('wifi-reveal', () => get<WifiData>('wifi', { reveal: '1' }), 60000);
  const [show, setShow] = useState(false);
  const full = reveal.data?.networks.find((x) => x.id === n.id);
  if (reveal.error) return <p class="row-extra error-text">{reveal.error}</p>;
  if (!full) return <div class="row-extra"><span class="skel" style={{ width: '176px', height: '176px' }} /></div>;
  const key = full.key ?? '';
  return (
    <div class="row-extra share">
      <Qr text={wifiQr(full.ssid, key, full.encryption, full.hidden)} label={`QR code to join ${full.ssid}`} />
      <div class="share-text">
        <p class="muted">Point a phone’s camera at the code to join “{full.ssid}”.</p>
        {key ? (
          <div class="field">
            <span class="label">Password</span>
            <div class="secret">
              <span class="mono">{show ? key : '•'.repeat(Math.min(key.length, 14))}</span>
              <button class="icon-btn" aria-label={show ? 'Hide password' : 'Show password'} onClick={() => setShow(!show)}>{show ? <EyeSlash size={17} /> : <Eye size={17} />}</button>
              <button class="icon-btn" aria-label="Copy password" onClick={async () => {
                try { await navigator.clipboard.writeText(key); showToast('Password copied.'); } catch { setShow(true); showToast('Copy didn’t work here. The password is shown instead.'); }
              }}><Copy size={17} /></button>
            </div>
          </div>
        ) : <p>No password: anyone nearby can join.</p>}
      </div>
    </div>
  );
}

function EditNetwork({ n, onDone }: { n: WifiNet; onDone: () => void }) {
  const [ssid, setSsid] = useState(n.ssid);
  const [key, setKey] = useState('');
  const [hidden, setHidden] = useState(n.hidden);
  const [busy, setBusy] = useState(false);
  const ssidBad = ssid.length < 1 || new TextEncoder().encode(ssid).length > 32;
  const keyBad = key.length > 0 && (key.length < 8 || key.length > 63);
  const body: Record<string, unknown> = { id: n.id };
  if (ssid !== n.ssid) body.ssid = ssid;
  if (key) body.key = key;
  if (hidden !== n.hidden) body.hidden = hidden;
  const changed = Object.keys(body).length > 1;

  return (
    <form class="row-extra form" onSubmit={async (e) => {
      e.preventDefault();
      if (ssidBad || keyBad || !changed) return;
      setBusy(true);
      if (await run('wifi_set', body, `“${n.ssid}”`, 'WiFi saved.')) onDone();
      setBusy(false);
    }}>
      <div class="two">
        <div class="field">
          <label for={'ssid-' + n.id}>Name</label>
          <input id={'ssid-' + n.id} class="input" value={ssid} maxLength={32} aria-invalid={ssidBad} onInput={(e) => setSsid((e.target as HTMLInputElement).value)} />
          {ssidBad && <p class="error-text">1 to 32 characters.</p>}
        </div>
        <div class="field">
          <label for={'key-' + n.id}>New password</label>
          <input id={'key-' + n.id} class="input" type="text" autoComplete="new-password" spellcheck={false} value={key} maxLength={63} placeholder="Leave empty to keep it" aria-invalid={keyBad}
            onInput={(e) => setKey((e.target as HTMLInputElement).value)} />
          {keyBad ? <p class="error-text">8 to 63 characters.</p> : <p class="help">8 to 63 characters.</p>}
        </div>
      </div>
      <label class="check"><input type="checkbox" checked={hidden} onChange={(e) => setHidden((e.target as HTMLInputElement).checked)} />Hide the name (devices must type it to join)</label>
      {(body.ssid || body.key) && <p class="note">Devices on “{n.ssid}” drop off and need the {body.ssid && body.key ? 'new name and password' : body.ssid ? 'new name' : 'new password'}. If this computer is on it, join again within 90 seconds or the router puts the old settings back.</p>}
      <div class="actions-row">
        <button class="btn small" disabled={busy || ssidBad || keyBad || !changed}>Save</button>
        <button type="button" class="btn quiet small" onClick={onDone}>Cancel</button>
      </div>
    </form>
  );
}

const CHANNELS: Record<string, number[]> = {
  '2g': [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13],
  '5g': [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 149, 153, 157, 161, 165],
  '6g': [1, 5, 21, 37, 53, 69, 85, 101, 117, 133, 149, 165, 181, 197, 213, 229],
};
const WIDTHS: Record<string, number[]> = { '2g': [20, 40], '5g': [20, 40, 80, 160], '6g': [20, 40, 80, 160, 320] };
const POWERS = ['', '23', '20', '17', '14', '10'];

function RadioRow({ r, nets }: { r: Radio; nets: number }) {
  const [edit, setEdit] = useState(false);
  const [busy, setBusy] = useState(false);
  const can = canChange.value;
  const family = /^[A-Z]+/.exec(r.htmode)?.[0] ?? (r.band === '2g' ? 'HT' : 'VHT');
  const width = /\d+$/.exec(r.htmode)?.[0] ?? '';
  const [ch, setCh] = useState(r.channel);
  const [wd, setWd] = useState(width);
  const [pw, setPw] = useState(r.txpower);
  const name = `${BAND[r.band] ?? r.band} radio`;
  const body: Record<string, unknown> = { id: r.id };
  if (ch !== r.channel) body.channel = ch;
  if (wd !== width && wd) body.htmode = family + wd;
  if (pw !== r.txpower) body.txpower = pw;
  const changed = Object.keys(body).length > 1;

  return (
    <div class="row-block">
      <div class="row">
        <span class={'dev-icon' + (r.enabled ? '' : ' off')}><Broadcast size={18} /></span>
        <span class="text">
          <span class="title">{name}</span>
          <span class="sub num">
            {!r.enabled ? 'Off' : <>
              Channel {r.live_channel ?? r.channel}{r.channel === 'auto' ? ' (picked by the router)' : ''}, {width ? `${width} MHz` : r.htmode}, {r.txpower ? `${r.txpower} dBm` : 'full power'}
              {r.enabled && !r.up ? <span class="error-text">, not running</span> : null}
            </>}
          </span>
        </span>
        <span class="actions">
          {can && r.enabled && <button class="icon-btn" aria-label={`Change ${name}`} title="Change" aria-pressed={edit} onClick={() => setEdit(!edit)}><PencilSimple size={18} /></button>}
          <Switch on={r.enabled} disabled={!can || busy} label={`${name} ${r.enabled ? 'on' : 'off'}`} onChange={async (on) => {
            if (!on && !await ask(`Turn off the ${name}?`, `Its ${nets} WiFi ${nets === 1 ? 'network goes' : 'networks go'} off with it. If this computer is on one, the router turns the radio on again after 90 seconds.`, 'Turn off')) return;
            setBusy(true);
            await run('radio_set', { id: r.id, enabled: on }, `the ${name}`, on ? `The ${name} is on.` : `The ${name} is off.`);
            setBusy(false);
          }} />
        </span>
      </div>
      {edit && (
        <form class="row-extra form" onSubmit={async (e) => {
          e.preventDefault();
          if (!changed) return;
          setBusy(true);
          if (await run('radio_set', body, `the ${name}`, 'Radio saved.')) setEdit(false);
          setBusy(false);
        }}>
          <div class="three">
            <div class="field">
              <label for={'ch-' + r.id}>Channel</label>
              <select id={'ch-' + r.id} class="input" value={ch} onChange={(e) => setCh((e.target as HTMLSelectElement).value)}>
                <option value="auto">Automatic</option>
                {(CHANNELS[r.band] ?? []).map((c) => <option value={String(c)}>{c}</option>)}
              </select>
            </div>
            <div class="field">
              <label for={'wd-' + r.id}>Width</label>
              <select id={'wd-' + r.id} class="input" value={wd} onChange={(e) => setWd((e.target as HTMLSelectElement).value)}>
                {(WIDTHS[r.band] ?? [20]).map((x) => <option value={String(x)}>{x} MHz</option>)}
              </select>
            </div>
            <div class="field">
              <label for={'pw-' + r.id}>Power</label>
              <select id={'pw-' + r.id} class="input" value={pw} onChange={(e) => setPw((e.target as HTMLSelectElement).value)}>
                {POWERS.map((p) => <option value={p}>{p ? `${p} dBm` : 'Full'}</option>)}
              </select>
            </div>
          </div>
          <p class="help">Not every channel is allowed in every country ({r.country || 'not set'}); if the radio doesn’t start, the router puts the old setting back. Wider is faster up close, narrower reaches further and crowds less.</p>
          <div class="actions-row">
            <button class="btn small" disabled={busy || !changed}>Save</button>
            <button type="button" class="btn quiet small" onClick={() => { setEdit(false); setCh(r.channel); setWd(width); setPw(r.txpower); }}>Cancel</button>
          </div>
        </form>
      )}
    </div>
  );
}

const HOURS: [number, string][] = [[0, 'Stays on'], [2, '2 hours'], [4, '4 hours'], [8, '8 hours'], [24, '1 day']];

function Guest({ w }: { w: WifiData | null }) {
  const g = w?.guest;
  const can = canChange.value;
  const [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false);
  const [hours, setHours] = useState(0);
  const first = g?.networks[0];
  const clients = g?.networks.reduce((a, n) => a + n.clients.length, 0) ?? 0;

  return (
    <section class="panel" aria-labelledby="guest-h">
      <div class="panel-head">
        <h2 id="guest-h">Guest WiFi</h2>
        {g?.exists && <span class="right"><Switch on={g.enabled} disabled={!can || busy} label={`Guest WiFi ${g.enabled ? 'on' : 'off'}`} onChange={async (on) => {
          setBusy(true);
          await run(on && hours ? 'guest_setup' : 'guest_enable', on && hours ? { enabled: true, hours } : { on }, 'guest WiFi', on ? 'Guest WiFi is on.' : 'Guest WiFi is off.');
          setBusy(false);
        }} /></span>}
      </div>
      {!w ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '120px' }} /></div>
        : !g!.exists || editing ? (
          <GuestForm g={g!} first={first} onDone={() => setEditing(false)} cancel={g!.exists} />
        ) : (
          <div class="panel-body guest">
            <p class="muted">A separate network for visitors: internet only, they can’t see your devices or each other.</p>
            <dl class="facts-list compact">
              <dt>Name</dt><dd>{first?.ssid}</dd>
              <dt>Status</dt><dd>{g!.enabled ? <>{clients} {clients === 1 ? 'guest' : 'guests'} on it{g!.off_at ? <span class="faint">, turns off at {new Date(g!.off_at * 1000).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' })}</span> : null}</> : 'Off'}</dd>
              <dt>Addresses</dt><dd class="mono">{g!.subnet.replace(/\.1$/, '.x')}</dd>
            </dl>
            {can && !g!.enabled && (
              <div class="field">
                <label for="guest-hours">When turned on</label>
                <select id="guest-hours" class="input" value={String(hours)} onChange={(e) => setHours(+(e.target as HTMLSelectElement).value)}>
                  {HOURS.map(([h, t]) => <option value={String(h)}>{h ? `Turns off after ${t}` : t}</option>)}
                </select>
              </div>
            )}
            {can && g!.enabled && first && <Share n={first} />}
            {can && <div class="actions-row"><button class="btn quiet small" onClick={() => setEditing(true)}><PencilSimple size={15} />Change name or password</button></div>}
          </div>
        )}
    </section>
  );
}

function GuestForm({ g, first, onDone, cancel }: { g: WifiData['guest']; first?: WifiNet; onDone: () => void; cancel: boolean }) {
  const can = canChange.value;
  const [ssid, setSsid] = useState(first?.ssid ?? 'Guest');
  const [key, setKey] = useState('');
  const [hours, setHours] = useState(0);
  const [busy, setBusy] = useState(false);
  const ssidBad = ssid.length < 1 || ssid.length > 32;
  const keyBad = key.length > 0 && (key.length < 8 || key.length > 63);
  if (!can) return <div class="empty"><UsersThree size={24} /><p>Guest WiFi isn’t set up. An admin can set it up here.</p></div>;
  return (
    <form class="panel-body form" onSubmit={async (e) => {
      e.preventDefault();
      if (ssidBad || keyBad) return;
      setBusy(true);
      const body: Record<string, unknown> = { ssid, enabled: g.exists ? g.enabled : true, hours };
      if (key) body.key = key;
      if (await run('guest_setup', body, 'guest WiFi', g.exists ? 'Guest WiFi saved.' : 'Guest WiFi is on.')) onDone();
      setBusy(false);
    }}>
      {!g.exists && <p class="muted">A separate network for visitors: internet only, they can’t see your devices or each other. It gets its own addresses and works on every radio.</p>}
      <div class="field">
        <label for="g-ssid">Name</label>
        <input id="g-ssid" class="input" value={ssid} maxLength={32} aria-invalid={ssidBad} onInput={(e) => setSsid((e.target as HTMLInputElement).value)} />
      </div>
      <div class="field">
        <label for="g-key">{g.exists ? 'New password' : 'Password'}</label>
        <input id="g-key" class="input" type="text" autoComplete="new-password" spellcheck={false} value={key} maxLength={63} aria-invalid={keyBad}
          placeholder={g.exists ? 'Leave empty to keep it' : 'Leave empty to make one up'} onInput={(e) => setKey((e.target as HTMLInputElement).value)} />
        {keyBad ? <p class="error-text">8 to 63 characters.</p> : <p class="help">8 to 63 characters.</p>}
      </div>
      {(!g.exists || g.enabled) && (
        <div class="field">
          <label for="g-hours">Turn off by itself</label>
          <select id="g-hours" class="input" value={String(hours)} onChange={(e) => setHours(+(e.target as HTMLSelectElement).value)}>
            {HOURS.map(([h, t]) => <option value={String(h)}>{h ? `After ${t}` : 'Never'}</option>)}
          </select>
        </div>
      )}
      <div class="actions-row">
        <button class="btn small" disabled={busy || ssidBad || keyBad}>{g.exists ? 'Save' : 'Set up guest WiFi'}</button>
        {cancel && <button type="button" class="btn quiet small" onClick={onDone}>Cancel</button>}
      </div>
    </form>
  );
}
