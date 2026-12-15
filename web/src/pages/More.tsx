import { CaretRight } from '@phosphor-icons/react';
import { Shell, NAV } from '../Shell';
import { me, signOut, theme, setTheme, type Theme } from '../state';

const THEMES: [Theme, string][] = [['system', 'Automatic'], ['light', 'Light'], ['dark', 'Dark']];

// Phones: the pages that don't fit in the bottom bar.
export function More() {
  const items = NAV.slice(4).filter((i) => !i.owner || me.value?.role === 'owner');
  return (
    <Shell title="More">
      <div class="panel rows">
        {items.map(({ page, label, icon: I }) => (
          <a class="row" href={'#/' + page} style={{ color: 'var(--ink)', textDecoration: 'none' }}>
            <span class="dev-icon"><I size={18} /></span>
            <span class="text title">{label}</span>
            <CaretRight size={16} class="faint" />
          </a>
        ))}
      </div>
      <div class="field" style={{ marginTop: '24px' }}>
        <label id="theme-l">Theme</label>
        <div class="segmented" role="group" aria-labelledby="theme-l">
          {THEMES.map(([t, name]) => <button type="button" aria-pressed={theme.value === t} onClick={() => setTheme(t)}>{name}</button>)}
        </div>
      </div>
      <div style={{ marginTop: '20px' }}>
        <button class="btn quiet wide" onClick={() => void signOut()}>Sign out</button>
      </div>
    </Shell>
  );
}
