import { useState, useRef, useEffect } from 'preact/hooks';
import { ShieldCheck, ArrowCounterClockwise, UsersThree } from '@phosphor-icons/react';
import { Logo } from '../ui/Logo';
import { routerName, signIn } from '../state';
import { ApiError } from '../api';

type How = 'password' | 'key';

export function SignIn() {
  const [how, setHow] = useState<How>('password');
  const [value, setValue] = useState('');
  const [error, setError] = useState('');
  const [busy, setBusy] = useState(false);
  const input = useRef<HTMLInputElement>(null);

  useEffect(() => { input.current?.focus(); }, [how]);

  async function submit(e: Event) {
    e.preventDefault();
    if (!value.trim()) {
      setError(how === 'password' ? 'Type the router password.' : 'Paste your Doorman key.');
      return;
    }
    setBusy(true);
    setError('');
    try {
      await signIn(how === 'password' ? { password: value } : { key: value.trim() });
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Something went wrong. Try again.');
      setValue('');
      input.current?.focus();
    } finally {
      setBusy(false);
    }
  }

  function pick(h: How) {
    setHow(h);
    setValue('');
    setError('');
  }

  const id = 'signin-' + how;
  return (
    <div class="signin">
      <main class="signin-main">
        <div class="signin-brand"><Logo size={30} /> Doorman</div>

        <form class="signin-form fade-in" onSubmit={submit} noValidate>
          <div>
            <h1>Sign in to {routerName.value || 'your router'}</h1>
            <p class="lead">Use the router password, or a Doorman key from the phone app.</p>
          </div>

          <div class="segmented" role="group" aria-label="Sign in with">
            <button type="button" aria-pressed={how === 'password'} onClick={() => pick('password')}>Router password</button>
            <button type="button" aria-pressed={how === 'key'} onClick={() => pick('key')}>Doorman key</button>
          </div>

          <div class="field">
            <label for={id}>{how === 'password' ? 'Router password' : 'Doorman key'}</label>
            <input
              ref={input}
              id={id}
              class="input mono"
              {...{ type: how === 'password' ? 'password' : 'text' } as { type: 'text' }}
              autocomplete={how === 'password' ? 'current-password' : 'off'}
              spellcheck={false}
              value={value}
              aria-invalid={!!error}
              aria-describedby={id + '-help'}
              onInput={(e) => setValue((e.target as HTMLInputElement).value)}
            />
            {error
              ? <p class="error-text" id={id + '-help'} role="alert">{error}</p>
              : <p class="help" id={id + '-help'}>
                  {how === 'password'
                    ? 'The same password as LuCI. Signs you in as the owner.'
                    : 'The invite link from the phone app (People, Invite someone), or the key that doorman pair shows on the router.'}
                </p>}
          </div>

          <button class="btn wide" type="submit" disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
        </form>

        <p class="signin-foot">Stays signed in on this browser for 7 days, or until you sign out.</p>
      </main>

      <aside class="signin-side" aria-hidden="true">
        <div class="facts">
          <div class="fact"><ShieldCheck size={20} weight="regular" /><span><b>Runs on your router</b>No cloud account, no server in between.</span></div>
          <div class="fact"><ArrowCounterClockwise size={20} /><span><b>Changes undo themselves</b>If a change cuts you off, the router puts it back.</span></div>
          <div class="fact"><UsersThree size={20} /><span><b>One key per person</b>Admins change things, viewers only look.</span></div>
        </div>
      </aside>
    </div>
  );
}
