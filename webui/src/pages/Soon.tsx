import { ArrowSquareOut } from '@phosphor-icons/react';
import { Shell, NAV } from '../Shell';
import { me } from '../state';
import type { Page } from '../route';

// Pages the web app doesn't have yet. Says so plainly and points to where the
// setting is today.
export function Soon({ page }: { page: Page }) {
  const title = NAV.find((n) => n.page === page)?.label ?? 'Doorman';
  return (
    <Shell title={title}>
      <div class="soon fade-in">
        <h2>{title} isn’t in the web app yet</h2>
        <p>The web app is new, and its pages are coming in over the next updates. Until then, {title.toLowerCase()} settings are in the Doorman phone app{me.value?.role === 'viewer' ? '' : ', and in LuCI'}.</p>
        {me.value?.role !== 'viewer' && (
          <div class="links">
            <a class="btn quiet" href="/cgi-bin/luci/" target="_blank" rel="noopener">Open LuCI <ArrowSquareOut size={16} /></a>
          </div>
        )}
      </div>
    </Shell>
  );
}
