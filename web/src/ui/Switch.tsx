// An on/off switch. A real button with role="switch", so keyboards and screen
// readers treat it like one.
export function Switch({ on, onChange, label, disabled }: { on: boolean; onChange: (on: boolean) => void; label: string; disabled?: boolean }) {
  return (
    <button type="button" role="switch" aria-checked={on} aria-label={label} title={label} class="switch" disabled={disabled}
      onClick={() => onChange(!on)}>
      <span class="knob" />
    </button>
  );
}
