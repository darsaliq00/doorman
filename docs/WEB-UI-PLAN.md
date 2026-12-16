# Doorman Web: plan

A browser front end for Doorman, served by the router itself, that replaces
LuCI for everyday use. You type `doorman.lan` and get Doorman; `openwrt.lan`
(or the router's IP) still opens LuCI, untouched.

Status: all 7 phases built and tried on a real router (OpenWrt 25.12): doorman.lan, sign-in, Home with the live network map, Devices with the device panel, WiFi (networks, QR codes, radios, guest WiFi), Internet (connection, backup internet, speed test, lag test, SQM), Router (about, lights, LuCI without a password, restart, firmware upgrade, backup and restore, schedules) People (invites with a QR code for the phone app, removing people, the activity log with undo), Store (browse, search, install, remove and update packages, following the router's job queue), Protection (AdGuard Home: setup, blocking on/off and pause, stats, latest requests with block/allow, block lists), VPN (WireGuard profiles from a .conf file, on/off, kill switch, which devices use each) and Traffic (live connections, apps in use, data use over 7, 30 or 60 days, CSV downloads; programs by CPU and memory on the Router page). Phase 7: the tailnet HTTPS address (Router page, owner turns it on; needs HTTPS certificates turned on for the tailnet) and the installable app (manifest, icons, a service worker that keeps the app's files but never the API).

## 1. Goals and non-goals

Goals
- Everything the Android app does that makes sense in a browser, on any OS.
- Opens at `http://doorman.lan` with no port number. `doorman.local` too, where the
  client supports mDNS (see section 4).
- Looks like a carefully designed product, not a LuCI theme and not an
  AI-generated dashboard (see section 6).
- Small: the whole UI under 150 KB gzipped including fonts, so it fits on
  16 MB-flash routers as an optional package.
- No new daemon. The existing ucode API does the work.

Non-goals (for now)
- The UniFi-style controller (many routers, adoption). The web UI is built so it
  can grow into that later, but v1 talks to the router that serves it.
- Push alerts when the page is closed. The phone app keeps that job.
- Replacing LuCI completely. Doorman links to LuCI for the rare deep settings.

## 2. Where we stand against the others

| | Doorman Web | Lookout | GlassWrt | router-dash / shiny-eureka |
|---|---|---|---|---|
| Runs on | router | router | router (LuCI theme) | separate PC/phone |
| Login | router password or a per-person key, roles | one shared key | LuCI login | none / app login |
| Remote | built into tailnet, real HTTPS | set up Tailscale or Cloudflare yourself | no | Cloudflare tunnel |
| Changes that could cut you off | auto-rollback unless confirmed | no | no | no |
| New devices need approval | yes | no | no | no |
| Phone app with alerts | yes | no | no | no |
| Network map | yes (live traffic on the lines) | yes | yes | Wi-Fi map |

What we must match from Lookout to not look behind: live connections list,
"apps in use", per-service CPU, CSV export, 30-day history. These are later
phases (section 9), not v1.

## 3. Architecture

```
browser ── http://doorman.lan/ ──> uhttpd (main, port 80, same one LuCI uses)
                                     ├─ /doorman.html      host check: doorman.* -> /doorman/, else -> LuCI
                                     ├─ /doorman/          the web app (static, gzipped)
                                     └─ /cgi-bin/doorman   symlink to the existing api
phone app ── :8099 /cgi-bin/api (unchanged)
```

- Same origin for UI and API: no CORS, cookies work, nothing extra listening.
- The phone app keeps port 8099; nothing changes for it.
- `uhttpd.main.index_page` gets `doorman.html` added in front of `index.html`.
  `doorman.html` is ten lines: if `location.hostname` starts with `doorman`, go to
  `/doorman/`, otherwise go to `/cgi-bin/luci/`. So `openwrt.lan` still lands in
  LuCI. We do not overwrite LuCI's `/www/index.html` (owned by `luci-base`).
- Live data: short polling while the tab is visible (status every 10 s, devices
  every 5 s, speeds every 2 s on pages that show them), nothing while it's
  hidden. No `wait` long-poll: it holds a CGI process for up to 25 s, and the
  main web server (shared with LuCI) has only a few slots.

## 4. doorman.lan and doorman.local

`doorman.lan` (primary)
- Setup adds a dnsmasq host record pointing at the LAN address:
  `uci add dhcp domain; set name='doorman'; set ip=<lan ip>` (and the IPv6 ULA).
- Re-written by the existing hotplug when the LAN address changes.
- Works for every device that uses the router's DNS. It does not work when a
  browser uses its own secure DNS (Chrome/Firefox DoH) or a device has custom DNS.
  Fallback shown in docs and on the phone app: the router's IP.

`doorman.local` (optional)
- `.local` is answered by mDNS, not DNS. OpenWrt's `umdns` announces the system
  hostname, so `doorman.local` works if the router's hostname is `doorman`.
- Offer it as a choice in setup ("Name this router doorman"), never change the
  hostname silently, because it also changes `openwrt.lan` and what users see in
  other tools.

Over the tailnet
- `tailscale serve` on the router gives `https://<router>.<tailnet>.ts.net` with a
  real certificate. That is the remote address, and the only one where the
  browser allows "Install app" (PWA needs HTTPS).

## 5. Login and security

- Two ways in:
  1. Router password (root), checked through rpcd `session login` over ubus,
     exactly like LuCI. Maps to the owner role.
  2. A person's Doorman key (scan the QR with the laptop webcam or paste it).
     Keeps the Admin / Viewer roles that already exist.
- After login the API sets a session cookie: `HttpOnly; SameSite=Strict; Path=/`.
  The token never sits in `localStorage` or a URL.
- `api` accepts the cookie as well as the `Authorization: Bearer` header the app
  sends. Every POST that comes with the cookie must carry an `Origin` header for
  this same host, which browsers always send with a POST and another site's page
  can't fake, and its body must be JSON, which another site can only send
  after a CORS preflight the router never allows. (uhttpd passes only a fixed list of headers to CGI scripts, so a
  custom header like `X-Doorman` never reaches the API.)
- Strict CSP on `/doorman/`: `default-src 'self'; connect-src 'self';
  img-src 'self' data:; frame-ancestors 'none'`. No CDNs, no inline script.
- Login rate limit: 5 tries, then a 5-minute wait, logged in the activity log.
- On the LAN this is plain HTTP, same as LuCI on OpenWrt by default. Stated in
  the docs; the tailnet address is HTTPS.

## 6. Design direction

Design read: an everyday control panel for home users and tinkerers, calm and
confident, closer to a well-made native app than to an admin panel. Own token
system, no UI kit look.

Dials: variance 3, motion 4, density 6 (it is a tool: predictable layout,
motion only where it tells you something, enough on screen to be useful).

What makes it not look AI-made
- No gradients behind headings, no glass, no glowing buttons, no purple.
- No row of three equal cards. Home is built around the network map, with a
  narrow status column beside it.
- No emoji anywhere (the package store categories in `pkgs.uc` get icons instead).
- Real wording from the app, short and plain. No "seamless", no taglines.
- Status color only where it means status (online, waiting, blocked). Everything
  else is neutral plus one blue.
- Numbers in tabular figures so speeds and counters do not jump.

Tokens
- Accent: the app's brand blue `#1E6FD9`, one accent only.
- Neutrals: one cool grey ramp, light and dark (follows the system, toggle in
  settings). No pure black or white.
- Status: green `#2E7D32`, amber `#C77700`, red `#C62828` (from the app).
- Traffic: down `#2A78D6`, up `#EB6834` (already chosen to be colour-blind safe).
- Type: Geist Sans + Geist Mono, self-hosted, Latin subset, variable woff2
  (about 52 KB together). Mono for MAC/IP addresses and numbers.
- Radius: 10 px for panels, 8 px for inputs and buttons, full round only for
  avatars and status chips.
- Icons: Phosphor (regular weight, tree-shaken, only the ones used).

Layout
- Desktop: left rail (Home, Devices, WiFi, Internet, Network, Protection, Store,
  Router, People), content column up to 1280 px. `Ctrl+K` opens search, reusing
  the app's search model.
- Mobile browser: rail becomes a bottom bar with five items plus More.
- Lists that are really tables (devices, packages, ports) are tables with
  sticky headers and sortable columns, not stacks of cards.
- Every page has real loading skeletons, empty states that say what to do, and
  inline errors. Changes that the router may roll back show the countdown and a
  Keep button (the existing `confirm` flow).

Motion
- The map: dots moving along links with live traffic (same idea as the app).
- Page and panel changes: 150-200 ms fades/slides. Nothing loops except the map.
- All of it off under `prefers-reduced-motion`.

## 7. Network map on the web

- Data: `netmap` + `list` + `speed`, the same three calls the app uses.
- Port the layout logic from `NetMap.kt` (internet, router, mesh nodes, devices
  per parent, the "+N more" cap, wired/WiFi/mesh line styles) to TypeScript so
  both look and behave the same.
- Render with SVG for lines, nodes and labels (crisp, accessible, clickable).
  The moving traffic dots are SVG circles from a small pool, moved straight in
  the DOM each frame outside Preact, so a busy network doesn't re-render the
  page. With reduced motion the dots stand still.
- The layout is only redone when what's drawn changes (devices, names, links),
  not with every speed update, so the map doesn't jump around.
- Zoom and pan with wheel/pinch, click a device to open its side panel, keyboard
  focus moves between nodes.
- Home shows a compact map (click a device to open it); "Full map" opens it
  full size with drag, zoom and fit.

## 8. Code layout and build

```
doorman-console         its own repository: Vite + Preact + TypeScript
  src/api.ts            typed wrapper over the API actions
  src/pages/*.tsx
  src/map/              layout (ported from NetMap.kt) + renderer
  src/ui/               buttons, tables, sheets, toasts, tokens.css
  www/                  build output, committed so the router build needs no Node
```

- Preact + signals (about 10 KB), no CSS framework, plain CSS with custom
  properties. Pages other than Home are loaded the first time they're opened.
  Budget, gzipped: first load 60 KB of JS, all JS 160 KB, CSS 15 KB, fonts
  55 KB (`scripts/size.mjs` in doorman-console fails the build past it).
- Settings that could cut the router off go through the router's 90-second
  undo: the page confirms once the router still answers after the change
  (`src/change.ts`, like the phone app's `Api.change`). A bar under the top
  bar shows it, and offers "Keep change" for a change made elsewhere.
- `install.sh` and `openwrt/doorman/Makefile` gain a `doorman-web` package that
  copies `www/` to `/www/doorman/`, adds the symlink, `index_page` and the
  dnsmasq name. Uninstall removes all of it and restores `index_page`.
- CI (doorman-console): build, check the size budget, fail if the committed `www/` differs.

## 9. Phases

1. Foundation: hostname, `doorman.html` redirect, cookie login (router password
   and key), shell with rail, tokens, dark mode. Done when `doorman.lan` opens a
   login page on a real router and `openwrt.lan` still opens LuCI.
2. Home and Devices: status column, the network map, device table with
   approve/block/pause/rename, device side panel with graphs. Live updates.
3. WiFi and Internet: networks, guest WiFi with QR, radios, WAN, backup
   internet, speed test, bufferbloat test and SQM.
4. Router and People: reboot, lights, firmware, backup/restore, LuCI link,
   people and roles, activity log with Undo.
5. Store, Protection (AdGuard), VPN, schedules, limits, port forwards, VLANs, mesh.
6. Catch up with Lookout: live connections, apps in use, per-service CPU, CSV
   export, longer history.
7. Tailnet HTTPS address and installable PWA.

## 10. Open questions

- Is it fine that `doorman.local` needs the router's hostname to be `doorman`?
- Should the web UI be in the default install, or a separate `doorman-web`
  package for small-flash routers only? Plan assumes separate but installed by
  default when there is at least 4 MB free.
