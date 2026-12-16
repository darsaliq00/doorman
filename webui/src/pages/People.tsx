import { useEffect, useRef, useState } from 'preact/hooks';
import { Plus, Trash, Copy, ArrowCounterClockwise, WarningCircle, ClockCounterClockwise } from '@phosphor-icons/react';
import { get, post, ApiError, type Role } from '../api';
import { Shell } from '../Shell';
import { useShared, refreshShared } from '../live';
import { me, canChange } from '../state';
import { change } from '../change';
import { showToast } from '../ui/toast';
import { ask } from '../ui/ask';
import { Qr } from '../ui/Qr';
import { ago, dateTime } from '../format';

type Person = { id: string; name: string; role: Role; created?: number };
type Added = { id: string; name: string; role: Role; token: string; pair_url: string };
type Entry = { id: number; time: number; who: string; role: Role; action: string; text: string; undone: boolean; can_undo: boolean };

const ROLE_TEXT: Record<Role, string> = {
  owner: 'Owner: everything, including who has access',
  admin: 'Admin: changes settings',
  viewer: 'Viewer: only looks',
};
const msg = (e: unknown) => (e instanceof ApiError ? e.message : 'That didn’t work. Try again.');
// The router logs in its own words ("added Kabir (viewer)"): start it with a capital.
const cap = (s: string) => s.charAt(0).toUpperCase() + s.slice(1);

export function People() {
  const owner = me.value?.role === 'owner';
  return (
    <Shell title="People">
      <div class="split">
        <div class="stack">{owner ? <Everyone /> : (
          <section class="panel"><div class="panel-body"><p class="muted">Only the router’s owner can see and change who has access.</p></div></section>
        )}</div>
        <div class="stack"><Activity /></div>
      </div>
    </Shell>
  );
}

function Everyone() {
  const list = useShared<{ users: Person[] }>('users', () => get<{ users: Person[] }>('users'), 60000);
  const [adding, setAdding] = useState(false);
  const [added, setAdded] = useState<Added | null>(null);

  async function remove(p: Person) {
    if (!await ask(`Remove ${p.name}?`, `${p.name}’s key stops working at once, in the phone app and in the browser. You can invite them again later with a new key.`, 'Remove')) return;
    try { await post('user_del', { id: p.id }); await refreshShared('users'); void refreshShared('log'); showToast(`${p.name} can’t get in any more.`); }
    catch (e) { showToast(msg(e)); }
  }

  return (
    <section class="panel" aria-labelledby="ppl-h">
      <div class="panel-head">
        <h2 id="ppl-h">Who has access</h2>
        {!adding && !added && <button class="right btn quiet small" onClick={() => setAdding(true)}><Plus size={15} />Invite</button>}
      </div>
      {list.error ? <div class="empty" role="alert"><WarningCircle size={24} /><p>{list.error}</p></div>
        : !list.data ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '96px' }} /></div> : (
        <div class="rows">
          {list.data.users.map((p) => (
            <div class="row">
              <span class="avatar" aria-hidden="true">{(p.name || '?').slice(0, 1).toUpperCase()}</span>
              <span class="text">
                <span class="title">{p.id === 'owner' ? 'You (owner)' : p.name}</span>
                <span class="sub">{p.id === 'owner' ? 'Signs in with the router password' : ROLE_TEXT[p.role]}{p.created ? `, added ${ago(p.created)}` : ''}</span>
              </span>
              {p.id !== 'owner' && <button class="icon-btn" aria-label={`Remove ${p.name}`} title="Remove" onClick={() => void remove(p)}><Trash size={17} /></button>}
            </div>
          ))}
        </div>
      )}
      {adding && <Invite onDone={(a) => { setAdding(false); if (a) { setAdded(a); void refreshShared('users'); void refreshShared('log'); } }} />}
      {added && <Invited a={added} onDone={() => setAdded(null)} />}
    </section>
  );
}

function Invite({ onDone }: { onDone: (a: Added | null) => void }) {
  const [name, setName] = useState('');
  const [role, setRole] = useState<'admin' | 'viewer'>('viewer');
  const [busy, setBusy] = useState(false);
  const bad = !name.trim() || name.trim().length > 40;
  const field = useRef<HTMLInputElement>(null);
  useEffect(() => field.current?.focus(), []);
  return (
    <form class="panel-body form invite" onSubmit={async (e) => {
      e.preventDefault();
      if (bad) return;
      setBusy(true);
      try { onDone(await post<Added>('user_add', { name: name.trim(), role })); }
      catch (err) { showToast(msg(err)); setBusy(false); }
    }}>
      <div class="field">
        <label for="inv-n">Name</label>
        <input ref={field} id="inv-n" class="input" maxLength={40} value={name} autoComplete="off" onInput={(e) => setName((e.target as HTMLInputElement).value)} />
        <p class="help">Shows in the activity log next to what they change.</p>
      </div>
      <div class="field">
        <span class="label" id="inv-r">Can</span>
        <div class="segmented" role="group" aria-labelledby="inv-r">
          {(['viewer', 'admin'] as const).map((r) => (
            <button type="button" aria-pressed={role === r} onClick={() => setRole(r)}>{r === 'viewer' ? 'Only look' : 'Change settings'}</button>
          ))}
        </div>
        <p class="help">{role === 'viewer' ? 'Sees devices, WiFi and the internet, changes nothing.' : 'Changes everything except who has access. Can’t remove Doorman.'}</p>
      </div>
      <div class="actions-row">
        <button class="btn small" disabled={busy || bad}>{busy ? 'Making a key…' : 'Make a key'}</button>
        <button type="button" class="btn quiet small" onClick={() => onDone(null)}>Cancel</button>
      </div>
    </form>
  );
}

// The key is shown this once: the router keeps it but never sends it again.
function Invited({ a, onDone }: { a: Added; onDone: () => void }) {
  async function copy() {
    try { await navigator.clipboard.writeText(a.token); showToast('Key copied.'); }
    catch { showToast('Copy didn’t work here. Select the key and copy it by hand.'); }
  }
  return (
    <div class="panel-body form invited">
      <p><b>{a.name}</b> can come in now. Give them the key one of these ways; it isn’t shown again.</p>
      <div class="share">
        <Qr text={a.pair_url} label={`QR code that adds this router to ${a.name}’s Doorman app`} />
        <div class="share-text">
          <p class="muted">In the Doorman phone app: Add router, Scan QR code. Works from anywhere once the phone is on your Tailscale network.</p>
          <div class="field">
            <span class="label">Key, for signing in here at doorman.lan</span>
            <div class="secret">
              <span class="mono" style={{ userSelect: 'all' }}>{a.token}</span>
              <button class="icon-btn" aria-label="Copy key" onClick={() => void copy()}><Copy size={17} /></button>
            </div>
          </div>
          <p class="help">Send it in a private message, not a group. Anyone with it gets in as {a.role === 'admin' ? 'an admin' : 'a viewer'}.</p>
        </div>
      </div>
      <div class="actions-row"><button class="btn small" onClick={onDone}>Done</button></div>
    </div>
  );
}

function Activity() {
  const log = useShared<{ entries: Entry[] }>('log', () => get<{ entries: Entry[] }>('log', { n: '100' }), 30000);
  const can = canChange.value;
  const [busy, setBusy] = useState(0);

  async function undo(e: Entry) {
    if (!await ask('Undo this change?', `${cap(e.text)}. The settings it changed go back to how they were just before it.`, 'Undo', false)) return;
    setBusy(e.id);
    try { await change('undo', { id: e.id }, 'Undoing'); showToast('Undone.'); }
    catch (err) { showToast(msg(err)); }
    finally { setBusy(0); void refreshShared('log'); }
  }

  return (
    <section class="panel" aria-labelledby="log-h">
      <div class="panel-head"><h2 id="log-h"><ClockCounterClockwise size={17} class="h-icon" />Activity</h2></div>
      {log.error ? <div class="empty" role="alert"><WarningCircle size={24} /><p>{log.error}</p></div>
        : !log.data ? <div class="panel-body"><span class="skel" style={{ width: '100%', height: '160px' }} /></div>
        : log.data.entries.length === 0 ? <p class="panel-body muted">Nothing yet. Changes made from the app or here show up with who made them.</p> : (
        <ol class="rows log-list">
          {log.data.entries.map((e) => (
            <li class="row">
              <span class="text">
                <span class={e.undone ? 'title undone' : 'title'}>{cap(e.text)}</span>
                <span class="sub"><time dateTime={new Date(e.time * 1000).toISOString()} title={dateTime(e.time)}>{ago(e.time)}</time>, by {e.who}{e.undone ? ', undone' : ''}</span>
              </span>
              {can && e.can_undo && !e.undone && (
                <button class="btn quiet small" disabled={busy !== 0} onClick={() => void undo(e)}><ArrowCounterClockwise size={15} />{busy === e.id ? 'Undoing…' : 'Undo'}</button>
              )}
            </li>
          ))}
        </ol>
      )}
    </section>
  );
}
