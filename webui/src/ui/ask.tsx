import { signal } from '@preact/signals';
import { useEffect, useRef } from 'preact/hooks';

// A yes/no question in a real <dialog> (focus kept inside, Escape says no),
// instead of the browser's own confirm() box.
type Question = { title: string; body: string; yes: string; danger: boolean; answer: (ok: boolean) => void };
const current = signal<Question | null>(null);

export function ask(title: string, body: string, yes = 'OK', danger = true): Promise<boolean> {
  current.value?.answer(false);
  return new Promise((resolve) => {
    current.value = { title, body, yes, danger, answer: (ok) => { current.value = null; resolve(ok); } };
  });
}

export function AskDialog() {
  const ref = useRef<HTMLDialogElement>(null);
  const q = current.value;
  useEffect(() => {
    const d = ref.current;
    if (!d) return;
    if (q && !d.open) d.showModal();
    if (!q && d.open) d.close();
  }, [q]);
  return (
    <dialog ref={ref} class="ask" aria-labelledby="ask-h" onCancel={(e) => { e.preventDefault(); q?.answer(false); }}>
      {q && (
        <form method="dialog" onSubmit={(e) => { e.preventDefault(); q.answer(true); }}>
          <h2 id="ask-h">{q.title}</h2>
          <p>{q.body}</p>
          <div class="actions-row">
            <button type="button" class="btn quiet" onClick={() => q.answer(false)}>Cancel</button>
            <button class={'btn' + (q.danger ? ' solid-danger' : '')} autoFocus>{q.yes}</button>
          </div>
        </form>
      )}
    </dialog>
  );
}
