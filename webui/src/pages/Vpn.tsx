import { useRef, useState } from 'preact/hooks';
import { LockKey, Plus, Trash, PencilSimple, WarningCircle, X, UploadSimple } from '@phosphor-icons/react';
import { get, post, label, ApiError } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { useDevices } from '../devices';
import { canChange } from '../state';
import { change } from '../change';
import { showToast } from '../ui/toast';
import { Switch } from '../ui/Switch';
import { ask } from '../ui/ask';
import { ago, bytes } from '../format';

type Profile = {
  id: string; name: string; on: boolean; server: string; connected: boolean; last_handshake: number; down: number; up: number;
  dns: string; full: boolean; kill_switch: boolean; devices: number;
};
type Vpn = { installed: boolean; packages: string[]; mode: 'router' | 'ap' | string; profiles: Profile[] };

const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');

export function VpnPage() {
  const vpn = useShared<Vpn>('vpn', () => get<Vpn>('vpn'), 10000);
  const can = canChange.value;
  const [adding, setAdding] = useState(false);
  const v = vpn.data;
  return (
    <Shell title="VPN" right={can && v?.installed && v.mode !== 'ap' && !adding ? <button class="btn small" onClick={() => setAdding(true)}><Plus size={15} />Add a VPN</button> : null}>
      {vpn.error ? <div class="panel"><div class="empty" role="alert"><WarningCircle size={24} /><p>{vpn.error}</p></div></div>
        : !v ? <div class="panel"><div class="panel-body"><span class="skel" style={{ width: '100%', height: '160px' }} /></div></div>
        : !v.installed ? <NotInstalled pkgs={v.packages} />
        : v.mode === 'ap' ? <div class="panel"><div class="empty"><WarningCircle size={24} /><p>This router is an access point. VPNs have to run on the main router.</p></div></div>
        : (
          <div class="stack narrow">
            {adding && <AddVpn onDone={() => setAdding(false)} />}
            {v.profiles.length === 0 && !adding && (
              <section class="panel intro"><div class="panel-body form">
                <h2><LockKey size={20} class="h-icon" />Send chosen devices through a VPN</h2>
                <p class="muted">Add a WireGuard file from your VPN provider (Proton, Mullvad, a server of your own), then pick which devices use it. The others keep the normal internet. The VPN runs on the router, so TVs and consoles work too.</p>
                {can && <div class="actions-row"><button class="btn small" onClick={() => setAdding(true)}><Plus size={15} />Add a VPN</button></div>}
              </div></section>
            )}
            {v.profiles.map((p) => <ProfileCard p={p} />)}
          </div>
        )}
    </Shell>
  );
}

function NotInstalled({ pkgs }: { pkgs: string[] }) {
  const can = canChange.value;
  return (
    <section class="panel intro"><div class="panel-body form">
      <h2><LockKey size={20} class="h-icon" />VPN needs WireGuard</h2>
      <p class="muted">WireGuard isn’t installed on this router. It’s small (about 100 KB) and comes from OpenWrt’s own packages.</p>
      {can && <div class="actions-row"><button class="btn small" onClick={async () => {
        try { await post('pkg_install', { name: pkgs.join(' ') }); showToast('Installing WireGuard. Come back here in a minute.'); }
        catch (e) { showToast(msg(e)); }
      }}>Install WireGuard</button></div>}
    </div></section>
  );
}

function AddVpn({ onDone }: { onDone: () => void }) {
  const [name, setName] = useState('');
  const [conf, setConf] = useState('');
  const [kill, setKill] = useState(true);
  const [busy, setBusy] = useState(false);
  const file = useRef<HTMLInputElement>(null);
  const looksRight = /\[Interface\]/i.test(conf) && /\[Peer\]/i.test(conf);

  async function pick(f: File) {
    if (f.size > 16 * 1024) { showToast('That file is too big to be a WireGuard file.'); return; }
    setConf(await f.text());
    if (!name) setName(f.name.replace(/\.conf$/i, '').slice(0, 30));
  }
  return (
    <section class="panel" aria-labelledby="add-h">
      <div class="panel-head"><h2 id="add-h">Add a VPN</h2><button class="right icon-btn" aria-label="Cancel" onClick={onDone}><X size={18} /></button></div>
      <form class="panel-body form" onSubmit={async (e) => {
        e.preventDefault();
        if (!looksRight) return;
        setBusy(true);
        try { await change('vpn_add', { set: { name: name.trim(), conf, kill_switch: kill } }, 'Adding the VPN'); await refreshShared('vpn'); showToast('VPN added. Turn it on, then pick devices for it.'); onDone(); }
        catch (err) { showToast(msg(err)); }
        finally { setBusy(false); }
      }}>
        <div class="field">
          <span class="label">WireGuard file</span>
          <div class="actions-row">
            <button type="button" class="btn quiet small" onClick={() => file.current?.click()}><UploadSimple size={15} />Choose .conf file</button>
            <span class="faint">or paste it below</span>
          </div>
          <input ref={file} type="file" accept=".conf,text/plain" class="sr" tabIndex={-1} aria-hidden="true" onChange={(e) => { const f = (e.target as HTMLInputElement).files?.[0]; if (f) void pick(f); }} />
          <textarea class="input mono conf" rows={7} aria-label="WireGuard file contents" spellcheck={false} placeholder={'[Interface]\nPrivateKey = …\nAddress = 10.2.0.2/32\n\n[Peer]\nPublicKey = …\nEndpoint = 1.2.3.4:51820'} value={conf} onInput={(e) => setConf((e.target as HTMLTextAreaElement).value)} />
          {conf && !looksRight && <p class="error-text">This doesn’t look like a WireGuard file: it needs an [Interface] and a [Peer] part.</p>}
          <p class="help">It holds a private key: it goes to the router and isn’t shown again.</p>
        </div>
        <div class="field"><label for="vpn-n">Name</label><input id="vpn-n" class="input" maxLength={30} value={name} placeholder="Proton Netherlands" onInput={(e) => setName((e.target as HTMLInputElement).value)} /></div>
        <label class="check"><input type="checkbox" checked={kill} onChange={(e) => setKill((e.target as HTMLInputElement).checked)} />
          <span>Kill switch: if the VPN drops, its devices get no internet instead of the normal one</span></label>
        <div class="actions-row">
          <button class="btn small" disabled={busy || !looksRight}>{busy ? 'Adding…' : 'Add'}</button>
          <button type="button" class="btn quiet small" onClick={onDone}>Cancel</button>
        </div>
      </form>
    </section>
  );
}

function ProfileCard({ p }: { p: Profile }) {
  const can = canChange.value;
  const devs = useDevices();
  const [busy, setBusy] = useState(false);
  const [renaming, setRenaming] = useState(false);
  const [name, setName] = useState(p.name);
  const [pick, setPick] = useState('');
  const all = devs.data?.devices ?? [];
  const using = all.filter((d) => d.vpn === p.id);
  const others = all.filter((d) => d.vpn !== p.id && d.state === 'approved').sort((a, b) => label(a).localeCompare(label(b)));

  async function set(f: Partial<Profile>, what: string, done: string) {
    setBusy(true);
    try { await change('vpn_set', { id: p.id, set: f }, what); await refreshShared('vpn'); showToast(done); return true; }
    catch (e) { showToast(msg(e)); return false; }
    finally { setBusy(false); }
  }
  async function device(mac: string, vpn: string | null) {
    setBusy(true);
    try { await post('device_set', { mac, vpn }); await Promise.all([refreshShared('list'), refreshShared('vpn')]); }
    catch (e) { showToast(msg(e)); }
    finally { setBusy(false); }
  }
  async function remove() {
    if (!await ask(`Delete ${p.name}?`, using.length ? `Its ${using.length} device${using.length > 1 ? 's go' : ' goes'} back to the normal internet.` : 'You can add it again later from the same file.', 'Delete')) return;
    setBusy(true);
    try { await change('vpn_delete', { id: p.id }, 'Deleting the VPN'); await Promise.all([refreshShared('vpn'), refreshShared('list')]); showToast('VPN deleted.'); }
    catch (e) { showToast(msg(e)); setBusy(false); }
  }

  const status = !p.on ? 'Off' : p.connected ? `Connected${p.last_handshake ? `, last heard from ${ago(p.last_handshake)}` : ''}` : 'Trying to connect…';
  return (
    <section class="panel" aria-label={p.name}>
      <div class="panel-head">
        {renaming ? (
          <form class="rename" onSubmit={async (e) => { e.preventDefault(); if (name.trim() && await set({ name: name.trim() }, 'Renaming', 'Renamed.')) setRenaming(false); }}>
            <input class="input" maxLength={30} value={name} aria-label="VPN name" onInput={(e) => setName((e.target as HTMLInputElement).value)} />
            <button class="btn small" disabled={busy || !name.trim()}>Save</button>
            <button type="button" class="btn quiet small" onClick={() => { setRenaming(false); setName(p.name); }}>Cancel</button>
          </form>
        ) : (
          <>
            <h2><LockKey size={17} class="h-icon" />{p.name}</h2>
            {can && <button class="icon-btn" aria-label={`Rename ${p.name}`} title="Rename" onClick={() => setRenaming(true)}><PencilSimple size={16} /></button>}
          </>
        )}
        {!renaming && <span class="right"><Switch on={p.on} disabled={!can || busy} label={`${p.name} ${p.on ? 'on' : 'off'}`} onChange={(on) => void set({ on }, on ? 'Turning the VPN on' : 'Turning the VPN off', on ? 'VPN is on.' : 'VPN is off.')} /></span>}
      </div>
      <div class="panel-body form">
        <p class={'vpn-status ' + (p.on ? (p.connected ? 'ok' : 'wait') : 'off')}><span class="dot" aria-hidden="true" />{status}</p>
        <dl class="facts-list compact">
          <dt>Server</dt><dd class="mono">{p.server || 'Unknown'}</dd>
          <dt>Carries</dt><dd>{p.full ? 'All their internet' : 'Only some addresses (the VPN file limits it)'}</dd>
          {p.on && <><dt>Used</dt><dd class="num">{bytes(p.down)} down, {bytes(p.up)} up</dd></>}
        </dl>
        {p.full && (
          <label class="check">
            <input type="checkbox" checked={p.kill_switch} disabled={!can || busy} onChange={(e) => void set({ kill_switch: (e.target as HTMLInputElement).checked }, 'Changing the kill switch', 'Saved.')} />
            <span>Kill switch: if the VPN drops, its devices get no internet instead of the normal one</span>
          </label>
        )}
      </div>
      <div class="panel-head sub-head"><h3>Devices using it</h3><span class="right faint num">{using.length}</span></div>
      {using.length === 0 ? <p class="panel-body muted">None yet. Pick devices below; the rest keep the normal internet.</p> : (
        <div class="rows">
          {using.map((d) => (
            <div class="row">
              <span class="text"><span class="title">{label(d)}</span><span class="sub mono">{d.ip || d.mac}</span></span>
              {can && <button class="icon-btn" aria-label={`Take ${label(d)} off this VPN`} title="Back to the normal internet" disabled={busy} onClick={() => void device(d.mac, null)}><X size={17} /></button>}
            </div>
          ))}
        </div>
      )}
      {can && (
        <div class="panel-foot">
          <form class="add-device" onSubmit={(e) => { e.preventDefault(); if (pick) { void device(pick, p.id); setPick(''); } }}>
            <select class="input" aria-label="Device to send through this VPN" value={pick} onChange={(e) => setPick((e.target as HTMLSelectElement).value)}>
              <option value="">Choose a device…</option>
              {others.map((d) => <option value={d.mac}>{label(d)}{d.vpn_name ? ` (now on ${d.vpn_name})` : ''}</option>)}
            </select>
            <button class="btn quiet small" disabled={busy || !pick}>Add</button>
          </form>
          <button class="btn danger small" disabled={busy} onClick={() => void remove()}><Trash size={15} />Delete VPN</button>
        </div>
      )}
    </section>
  );
}
