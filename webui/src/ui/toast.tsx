import { signal } from '@preact/signals';

const message = signal<string | null>(null);
let timer = 0;

/** A short note at the bottom of the screen, for results of an action. */
export function showToast(text: string) {
  message.value = text;
  clearTimeout(timer);
  timer = window.setTimeout(() => { message.value = null; }, 4000);
}

export function Toast() {
  return message.value ? <div class="toast fade-in" role="status">{message.value}</div> : null;
}
