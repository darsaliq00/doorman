// The Doorman mark: the app's launcher icon (an arched door with a keyhole
// under a WiFi arc), from android/.../ic_launcher_foreground.xml.
export function Logo({ size = 28 }: { size?: number }) {
  return (
    <svg width={size} height={size} viewBox="14 14 80 80" aria-hidden="true">
      <rect x="14" y="14" width="80" height="80" rx="18" fill="var(--accent)" />
      <path d="M39 35a21 21 0 0 1 30 0" fill="none" stroke="#fff" stroke-opacity=".8" stroke-width="3.2" stroke-linecap="round" />
      <path d="M41 76V55a13 13 0 0 1 26 0v21z" fill="#fff" />
      <path d="M54 54.5m-4.2 0a4.2 4.2 0 1 0 8.4 0a4.2 4.2 0 1 0-8.4 0M51.8 57h4.4l1.2 10h-6.8z" fill="var(--accent)" />
      <path d="M35 77.5h38a1.5 1.5 0 0 1 0 3H35a1.5 1.5 0 0 1 0-3z" fill="#fff" />
    </svg>
  );
}
