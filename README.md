# Doorman

Manage your OpenWrt router from your phone, from anywhere, the way ISPs
manage their routers with TR-069, but private, and without any server in
the middle. The Android app has Tailscale built in, so it reaches your router
over your own tailnet; nothing is opened to the internet.

<a href="https://discord.gg/4DKrTpKwc5">
  <img src="https://img.shields.io/badge/Join%20the%20Discord-5865F2?style=for-the-badge&logo=discord&logoColor=white" alt="Join the Discord" height="41">
</a>
&nbsp;
<a href="https://t.me/+7fkhOTq1YRUyNWU1">
  <img src="https://img.shields.io/badge/Telegram-26A5E4?style=flat-square&logo=telegram&logoColor=white" alt="Telegram group" height="24">
</a>

## Screenshots

### Android

| Home | Devices | A phone with a new MAC | Device |
|:-:|:-:|:-:|:-:|
| <img src="docs/screenshots/01-home.jpeg" width="200" alt="Home"> | <img src="docs/screenshots/02-devices.jpeg" width="200" alt="Devices"> | <img src="docs/screenshots/25-new-mac.jpeg" width="200" alt="A phone with a new MAC"> | <img src="docs/screenshots/04-device-menu.jpeg" width="200" alt="Device"> |
| **Permissions per person** | **People** | **WiFi** | **Router** |
| <img src="docs/screenshots/26-permissions.jpeg" width="200" alt="Permissions per person"> | <img src="docs/screenshots/27-people.jpeg" width="200" alt="People"> | <img src="docs/screenshots/05-wifi.jpeg" width="200" alt="WiFi"> | <img src="docs/screenshots/06-router.jpeg" width="200" alt="Router"> |
| **VPN for chosen devices** | **Lag under load (bufferbloat)** | **Ad blocking (AdGuard Home)** | **Router status** |
| <img src="docs/screenshots/03-vpn.jpeg" width="200" alt="VPN for chosen devices"> | <img src="docs/screenshots/08-bufferbloat.jpeg" width="200" alt="Lag under load (bufferbloat)"> | <img src="docs/screenshots/09-adguard.jpeg" width="200" alt="Ad blocking (AdGuard Home)"> | <img src="docs/screenshots/28-router-status.jpeg" width="200" alt="Router status"> |
| **Store** | **Package updates** | **Package details** | **Terminal** |
| <img src="docs/screenshots/13-packages.jpeg" width="200" alt="Store"> | <img src="docs/screenshots/14-package-updates.jpeg" width="200" alt="Package updates"> | <img src="docs/screenshots/15-package-details.jpeg" width="200" alt="Package details"> | <img src="docs/screenshots/12-terminal.jpeg" width="200" alt="Terminal"> |
| **Family** | **Blocked sites** | **Power cut and "more time" alerts** | **Usage hours** |
| <img src="docs/screenshots/17-family.jpeg" width="200" alt="Family"> | <img src="docs/screenshots/18-blocked-sites.jpeg" width="200" alt="Blocked sites"> | <img src="docs/screenshots/19-alerts.jpeg" width="200" alt="Power cut and more time alerts"> | <img src="docs/screenshots/20-usage-hours.jpeg" width="200" alt="Usage hours"> |
| **Outages** | **Weekly report** | **Open port check** | **Best channel** |
| <img src="docs/screenshots/21-outages.jpeg" width="200" alt="Outages"> | <img src="docs/screenshots/22-weekly-report.jpeg" width="200" alt="Weekly report"> | <img src="docs/screenshots/23-open-ports.jpeg" width="200" alt="Open port check"> | <img src="docs/screenshots/24-best-channel.jpeg" width="200" alt="Best channel"> |
| **Data use** | **Themes** | **Dark mode** | **LuCI in the app** |
| <img src="docs/screenshots/29-data-use.jpeg" width="200" alt="Data use"> | <img src="docs/screenshots/30-theme.jpeg" width="200" alt="Themes"> | <img src="docs/screenshots/16-dark.jpeg" width="200" alt="Dark mode"> | <img src="docs/screenshots/11-luci.jpeg" width="200" alt="LuCI in the app"> |
| **Ports and cables** | **Speed tests** | **Network map** | **Timeline** |
| <img src="docs/screenshots/35-ports.jpeg" width="200" alt="Ports and cables"> | <img src="docs/screenshots/36-speed-tests.jpeg" width="200" alt="Speed tests"> | <img src="docs/screenshots/37-network-map.jpeg" width="200" alt="Network map"> | <img src="docs/screenshots/38-timeline.jpeg" width="200" alt="Timeline"> |

### Telegram bot

| Menu | Alerts with buttons | Family, ad blocking, who is home | Setting it up in the app |
|:-:|:-:|:-:|:-:|
| <img src="docs/screenshots/32-telegram-menu.jpeg" width="200" alt="Menu"> | <img src="docs/screenshots/31-telegram-alerts.jpeg" width="200" alt="Alerts with buttons"> | <img src="docs/screenshots/33-telegram-family.jpeg" width="200" alt="Family, ad blocking, who is home"> | <img src="docs/screenshots/34-telegram-setup.jpeg" width="200" alt="Setting it up in the app"> |

The chats are drawn from the bot's own messages; Telegram looks a little different.

### iPhone

A test version: see [iPhone app](#iphone-app-test-version).

| Devices | Network map | A phone with a new MAC | Permissions per person |
|:-:|:-:|:-:|:-:|
| <img src="docs/screenshots/iphone/01-devices.jpeg" width="200" alt="Devices"> | <img src="docs/screenshots/iphone/02-network-map.jpeg" width="200" alt="Network map"> | <img src="docs/screenshots/iphone/03-new-mac.jpeg" width="200" alt="A phone with a new MAC"> | <img src="docs/screenshots/iphone/04-permissions.jpeg" width="200" alt="Permissions per person"> |
| **Family** | **Data use** | **Router** | **Terminal** |
| <img src="docs/screenshots/iphone/05-family.jpeg" width="200" alt="Family"> | <img src="docs/screenshots/iphone/06-data-use.jpeg" width="200" alt="Data use"> | <img src="docs/screenshots/iphone/07-router.jpeg" width="200" alt="Router"> | <img src="docs/screenshots/iphone/08-terminal.jpeg" width="200" alt="Terminal"> |

The devices and numbers shown are examples.

## What it does

**Devices**
- New devices get **no internet and no access to your other devices** until
  you approve them, and your phone alerts you with **Approve / Block** buttons.
- **Internet only** for a new device you don't trust yet: it gets the internet, but
  neither reaches your other devices nor the router's settings, and they don't reach it.
- **Pause** a device's internet with one tap, or give it a **bedtime
  schedule** (e.g. off 23:00–07:00 on school nights).
- **Family profiles**: a child's devices together, with one pause, bedtime
  schedule and list of blocked sites. **+30 min / +1 hour** ends by itself, and
  children can **ask for more time**.
- **Homework mode**: one tap blocks games, videos and social media for a child for
  an hour or three, or until midnight. School sites stay on, YouTube if you like.
- **Blocked sites** per device or profile: YouTube, TikTok, Instagram, games or
  any site. A VPN or mobile data gets around it.
- **Usage hours**: when a device was online, for the last 7 days.
- **Speed limit** per device, or one that a family profile's devices share:
  separate download and upload, always, for an hour or three, or at set times.
  Download waits in a queue when the router has `tc` (SQM brings it), otherwise
  what goes over the limit is dropped.
- **Home or away alerts** for the devices you choose: when they join your
  network, and 5 minutes after they left (or 3, 10 or 15). Off until you turn it on.
- **Live speed** per device, with its last minute as a wave behind the number, and
  **data used**.
- **Data per device**: graphs per hour and per day, and the top sites and apps if
  the owner turns that on.
- **VPN per device**: send chosen devices' internet through a WireGuard VPN
  (from your provider's config), with a kill switch; the others keep the
  normal internet.
- **VPN for a whole WiFi**: everything on a network you added goes through one of
  those VPNs, with its DNS lookups, and nothing goes past it (no IPv6, and with the
  kill switch no internet while the VPN is down). Router, Networks, Internet through.
- **Split the internet bill**: say who has which devices, and see what everyone's part
  is: some of it the same for all, the rest by data used. Needs nlbwmon.
- **A phone with a new MAC address**: Doorman recognises it by its name and, when
  you confirm, moves its approval, limits and data use to the new address.
- **Kinds of device**: phones, TVs, cameras, printers and more get their own icon,
  worked out at home from their name, maker and DHCP request. You can change it.
- **Device names**: TVs, printers and speakers without a name are asked for the one
  they show on your network (mDNS and SSDP), so there are fewer unnamed devices.
- **Network map** with live traffic, mesh routers, **access points** on a cable and
  switches, each with its port and link speed.
- **Open its page**: the settings page of a printer, camera or storage box, in the
  app, also from away. The router passes that one page on over Tailscale, only to your
  phone, until you close it. Encrypted (https) pages open only at home.
- **Smart plugs and lights**: Tasmota, Shelly and WLED on and off, brightness, timers
  and set times. The router talks to them itself, without an account or a cloud.
- **Wake-on-LAN** for PCs, **fixed addresses**, the **device maker**
  (from the MAC address), rename, forget.

**WiFi** (no LuCI needed)
- Turn networks on/off, change **name and password**, hide them, and
  **share with a QR code**.
- **Guest WiFi** in one tap: its own network with internet only, no access to
  your devices, optional auto-off timer, QR to share.
- **Visitor cards**: a card with a QR code for one visitor. It stops by itself after
  some hours or days, counted from now or from when they join, and you see when they
  came and left (kept on the router for 30 days).
- **A password per person** on your own WiFi: take one away, and nobody else needs a
  new one. Uses WPA2, because WPA3 allows only one password.
- **Copy WiFi to access points**: change the name or password once, and the other
  routers in the app follow. A router whose WiFi doesn't come back undoes it.
- **Login page for guests**: your text and a Connect button, with an optional code.
- **WiFi walk test**: walk through the house with the phone and measure the signal
  and speed in every room. Doorman names the weak rooms and where an access point
  helps. The results stay on the phone. With a live signal meter, the speed while it
  measures, and a **house map** you arrange yourself.
- **WiFi radar**: your devices around the router (near the edge = weak), the rough
  direction of the router when you turn around once with the phone, and the networks
  around you with the ones that share your channel. The Android app asks for the
  location permission only there, because Android wants it for a list of networks;
  nothing is kept or sent.
- **Room radar**: after you teach the router each room once (20 seconds of walking),
  the house map shows which room each phone is in, and devices you don't know in red:
  where they are, when they are usually here, and a warmer or colder search with your
  own phone. Rooms, not exact spots, and it can be the wrong one. Only the owner sees
  it, and the router doesn't keep where anyone was.
- **Best channel by itself**: at 4 o'clock at night, only when another channel is
  clearly better, and back again if the WiFi doesn't return there. Off until you
  turn it on.
- **NFC sticker** for guests with Android phones: hold the phone against it to join.
- **New guest password** every week or month, and a scan for the **best channel**.
- Channel and channel width per radio, restart WiFi.

**Router**
- **Router status**: "all good" or what needs a look (storage, memory, heat, load,
  internet), how full everything is, and which programs keep the router busy.
- **Theme**: light, dark, pitch black for AMOLED screens, or like the phone, in
  six colours.
- **Downloads**: paste a link and the router saves the file on its USB drive, also
  with the phone off. Direct links only, no torrents.
- **System log** in the app, with a search and only the problems if you want.
  Only for people who have the permission "Logs".
- **Connection health**: every minute the router checks for packet loss to
  your ISP's gateway and to the internet; you get an **alert when your ISP is
  dropping packets** and a one-tap **report to send them**.
- **Outage log**: start, end, length and cause of each outage, to share with
  your ISP, and an alert after a **power cut** saying how long the router was off.
- **Reconnect the internet** now or at a set time, without a restart. Doorman also
  notices when your provider **resets the connection** every so many hours.
- **Alerts sent by the router** to ntfy, Telegram, Discord or a webhook, also
  while your phone sleeps. Off until you set it up.
- **Buttons in Telegram** under a new device: approve it, allow it for 24 hours or
  block it without opening the app, with undo. Only your own account counts, and
  no port is opened. Off until you turn it on.
- **A menu in Telegram**: send /menu to your own bot to see who is online, ping,
  test the speed, pause a child's devices until the morning, give extra time,
  switch the guest WiFi on for an hour, pause ad blocking, block a website, turn
  the router's lights off at night and more. Alerts get buttons too: a child
  asks for more time, and you answer right there.
  The app connects a new bot for you: paste its token and tap Start. Restarting
  from Telegram has its own switch and asks twice.
- **The same in Discord**: a bot of your own writes to you in a private chat, with
  the same buttons and /menu. (Alerts into a channel, through a webhook, stay
  possible too; those have no buttons.)
- **Holiday mode**: guest WiFi off, new devices blocked without asking, and a short
  report every morning until the day you pick.
- **Network guard**: an alert when a camera or smart device you picked uploads far
  more than it ever does, and when a second router hands out addresses in your
  network, with its name and port.
- **Programs**: what runs on the router, with start, stop and restart. What the
  router needs can only be restarted.
- **Weekly report** every Sunday: data, top devices, outages, new devices, ping.
- **Diagnostics** from the router: ping, traceroute, speed test.
- **Ports and cables**: every port as a picture, with its speed, traffic, cable
  errors and what is plugged in. Name a port, turn it off, restart its link, blink
  its light, or give it a job: home, guests, or cameras without internet. An alert
  when a cable gets slow, has errors or keeps losing its link.
- **Switches with OpenWrt**: Doorman runs on a managed switch too, with VLAN and speed
  limit per port, loop detection, port mirroring and joined ports. The switch shows
  on your main router's network map.
- **DNS**: Cloudflare, Google or AdGuard, encrypted if you like. Every change is
  tested, and taken back when it doesn't work.
- **Speed tests over time**: a graph of the results, and a test every night if you
  turn it on.
- **Lag under load (bufferbloat) test**: pings while loading the line in
  each direction and grades the extra delay A+ to F. Suggests and applies
  **SQM (cake)** at the right speed, or checks the SQM you already have.
- **Router check** (`doorman doctor`): what this router supports and exactly
  what to install or fix.
- **Reboot**, restart WiFi, **router lights** on/off (status LEDs, and
  Ethernet port lights where the hardware allows).
- **Backup internet**: a second cable, USB modem, phone or WiFi network takes over
  when the main connection fails. A backup WiFi that is out of reach never keeps
  your own WiFi off the air.
- Home network address and DHCP range, **port forwarding**, also for 1, 4 or 24 hours
  only: the port closes by itself.
- **Cast between networks**: phones in your main network find Chromecasts, speakers,
  printers and TVs in a network of their own.
- **House sheet**: one page to print, with the guest WiFi as a QR code and what to do
  when the internet is down.
- **Quick buttons** on Android and **Siri** on the iPhone: pause the kids, guest WiFi,
  game mode.
- **Firmware updates** that keep your packages and settings (via `owut`).
- **Backup** all settings to your phone, and restore them.
- **Automatic backup** to the app every week and before firmware upgrades.
- **Dynamic DNS** (DuckDNS, No-IP, Dynu or your own link), and an **open port
  check** of the devices at home.
- Full **LuCI** inside the app, **already logged in** (no password stored on
  the phone).
- **Terminal** inside the app, at the top of Home, with the keys a phone
  keyboard lacks (ESC, TAB, CTRL, ALT, arrows), copy and paste. On OpenWrt 25.12 it
  uses the router's own SSH server, with a key made for that one session, in up to six
  tabs, and connects again by itself.
- **Doorman in the browser** (`http://doorman.lan`): one button in App settings
  installs the web app on the router.

**On the phone**
- **Favourites** on Home: a row with up to six settings or actions you pick.
- **Home screen widgets** on Android: who's home, data today, internet and router health,
  the kids' time, new devices, guest WiFi as a QR code, smart plugs, and buttons you pick.
- **Long press the app's icon** for Terminal, Restart WiFi and Pause a device.

**Several routers and people**
- Manage **several routers** from one app (home, parents, office): tap the
  title bar to switch or add one. Alerts say which router they're about.
- **People and permissions**: invite someone as **Viewer** (look only),
  **Helper** (devices, limits, guest WiFi and tests) or **Admin** (everything
  except managing people), or pick exactly what they may do from 14
  permissions. Change it at any time, it counts at once. Each person gets
  their own key (a QR code); remove anyone with one tap.
- **Activity log**: who changed what and when, with **Undo** for setting
  changes (offered while nothing has changed those settings since).

**Router alerts** (each can be turned off in the app)
- Unexpected restart (power cut or crash), running hot, internet address
  changed, new SSH or LuCI login, storage almost full, new firmware
  available, plus internet down/up and ISP packet loss.
- **Background alerts on or off.** On: instant alerts, the app keeps a
  connection open (uses some battery). Off: nothing runs while the app is
  closed (its Tailscale connection stops a minute after you leave). New
  devices stay blocked on the router, and the app asks Approve / Block /
  Later for each one when you open it.

**Safety**
- Settings that could cut the router off (WiFi, address, guest network) are
  applied with **automatic undo**: if the app can't confirm the change within
  90 seconds, the router puts the old settings back.
- No factory reset from the app, on purpose.

## How it works

```
 Doorman app ──(its own Tailscale node)──► your tailnet ──► OpenWrt router
   │                                                          ├─ doorman agent + API :8099
   └─ LuCI screen ─► private local proxy (127.0.0.1) ─────────┴─ LuCI               :80
```

Like TR-069, the router (the "device") reports status and events (new device,
internet down, ISP packet loss…) and the app (the "management server") reads
and changes its settings. Here the link is your tailnet instead of an ISP's
server.

| Folder | What |
|---|---|
| `router/doorman/` | The router agent (ucode): devices, WiFi, LAN, system, diagnostics, health, HTTP API |
| `tsbridge/` | Go library embedding a Tailscale node (`tsnet`) plus the LuCI proxy; built into `android/app/libs/tsbridge.aar` |
| `android/` | The Android app (Kotlin, Material 3) |
| `ios/` | The iPhone app (SwiftUI, iOS 16 and newer) |

## Requirements

- OpenWrt 23.05 or newer (works with `opkg` and with `apk` on 25.x; tested on
  25.12; reports from 23.05 and 24.10 welcome), with the
  standard `ucode`, `nftables` (fw4) and `uhttpd`. 22.03 may work.
- To use the app away from home: Tailscale on the router (`doorman pair` sets it
  up). At home, or with your own VPN, **Direct connection** needs nothing extra.
- No Tailscale? A [Telegram or Discord bot](#without-tailscale-a-telegram-or-discord-bot)
  works from anywhere without it.
- Android 8.0+ (64-bit) phone.
- Routers with 64–128 MB RAM or very little free flash run in
  **small-router mode** (see below).

Optional packages the app can install for you when needed: `owut` (firmware
updates), `curl` (upload speed and bufferbloat upload test), `openssl-util` (buttons
and menu of a Discord bot), `sqm-scripts`
(bufferbloat fix), `etherwake` (Wake-on-LAN), `nlbwmon` (data used),
`mdio-tools` (port lights on MediaTek switches), `qrencode` (pairing QR).

Run `doorman doctor` (or **Router → Diagnostics → Router check** in the app) to see what
your router supports. The installer runs the same check first and stops if
something needed is missing. Tested routers are listed in
[docs/ROUTERS.md](docs/ROUTERS.md).

## Without Tailscale: a Telegram or Discord bot

Tailscale is only for using the app itself away from home. If you don't want it:

1. Set Doorman up from the app on your home WiFi, and turn off **Also use it away
   from home**. Tailscale isn't installed then.
2. In the app: **Router → Alerts sent by the router**, pick **Telegram**, and follow
   the steps. You make a bot with @BotFather, paste its token and tap Start. A bot
   you already have works too, if nothing else is using it.
3. Send /menu to your bot. The buttons and the menu are on now; each has its own
   switch on the same page.

**Discord instead?** Pick **Discord bot** in step 2. The app installs `openssl-util`
on the router if it isn't there (1 to 6 MB). Then make an application on
[Discord's developer page](https://discord.com/developers/applications), open **Bot**,
tap **Reset Token**, copy the token and paste it in the app. Last, add the bot to a
server that you are in; an empty one of your own is fine, and the bot asks for no
rights there. It writes to you in a private chat, and only the Discord account that
made the bot counts.

From anywhere, the bot can then approve, block and pause devices, answer a child who
asks for more time, block a website, pause ad blocking, switch guest WiFi, game mode
and the lights, and show status, ping, speed, data and who is home. The router asks
Telegram for your taps, or keeps a connection to Discord open, so no port is opened at
home.

- The bot doesn't change WiFi names and passwords, ports, DNS or firmware: that
  stays in the app.
- Only the account you connected is listened to. Whoever has that account
  can use the buttons, so give it a passcode and two-step verification.
- Alerts and answers, with the names of your devices, pass through Telegram or Discord.

## 1. Install on the router

**From the app** (easiest). Connect the phone to the router's WiFi, open
Doorman, tap **Set up Doorman on a router (with its password)** and type the
router's address and admin password. The app installs Doorman over SSH (the
router downloads what it needs), can install and sign in Tailscale for use
away from home (a switch you can turn off), and connects itself. The password is only used for that and is
never saved; the router's SSH key is remembered, so the app won't send the
password to a different machine at that address later.

**One line** from the router's command line. On the router (SSH in, e.g. `ssh root@192.168.1.1`):

```sh
uclient-fetch -qO- https://raw.githubusercontent.com/darsaliq00/doorman/main/install.sh | sh
```

If that one fails, use whichever download tool your router has; they do the same:

```sh
curl -fsSL https://raw.githubusercontent.com/darsaliq00/doorman/main/install.sh | sh
wget -qO- https://raw.githubusercontent.com/darsaliq00/doorman/main/install.sh | sh
```

It downloads the latest router package from
[Releases](https://github.com/darsaliq00/doorman/releases/latest)
(`.apk` on OpenWrt 25.x, `.ipk` on 23.05 / 24.10) and installs it.
([Read the script](install.sh) first if you like.) Run the same line again
later to update.

**Or install the package by hand:** download `doorman-*.apk` (OpenWrt 25.x) or
`doorman_*_all.ipk` (23.05 / 24.10) from
[Releases](https://github.com/darsaliq00/doorman/releases/latest), copy it to
the router, and install it:

```sh
scp -O doorman-4.13.0-r1.apk root@192.168.1.1:/tmp/     # from your computer
apk add --allow-untrusted /tmp/doorman-4.13.0-r1.apk    # OpenWrt 25.x
opkg install /tmp/doorman_4.13.0-r1_all.ipk             # OpenWrt 23.05 / 24.10
```

Removing it (`apk del doorman` / `opkg remove doorman`) takes out every rule
and gives every device normal internet again. The device list
(`/etc/config/doorman`) is kept.

**Or from the source folder** (for development: copy `router/doorman` to the
router, then run its installer). From Linux, macOS, Git Bash or Termux:

```sh
tar -cf - -C router doorman | ssh root@192.168.1.1 "mkdir -p /tmp && tar -xf - -C /tmp && sh /tmp/doorman/install.sh"
```

From Windows PowerShell or CMD (the pipe above breaks binary data in
Windows PowerShell 5.1):

```powershell
scp -O -r router/doorman root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "sh /tmp/doorman/install.sh"
```

Remove a folder install with `sh /usr/share/doorman/uninstall.sh`
(add `--purge` to also delete the device list).

The installer:
- approves every device already on your network (or with a DHCP lease or
  fixed address), so nothing you use gets cut off;
- starts the `doorman` service (device watcher + connection health);
- adds the API on port **8099** and a `tailscale` firewall zone where only
  the API (8099) and LuCI (80) are reachable;
- creates a random API token;
- keeps everything across firmware upgrades (folder install; a package keeps
  its settings and is reinstalled with the firmware by `owut`).

**Protection starts off.** Check the device list, then turn it on (in the app,
or `doorman enforce on`).

## 2. Connect the app

1. Install `Doorman.apk` from the
   [latest release](https://github.com/darsaliq00/doorman/releases/latest)
   (allow installing apps from your browser or file manager when asked).
2. On the router run `doorman pair` (install `qrencode` to see QR codes).
   If the router isn't signed in to Tailscale yet, it first shows a
   **login QR**: scan it with your phone and log in (Google, Microsoft, Apple
   or GitHub). Then it shows the pairing QR with the router address and token.
3. In the app, pick how it reaches the router:
   - **Built-in Tailscale** (default, works from anywhere, no Tailscale app
     needed): tap **Sign in with Tailscale** and log in with the **same
     account** as the router. The phone joins your tailnet as
     `device-guard-phone`.
   - **Direct connection** (switch on the setup screen): the app doesn't join
     your tailnet. It talks to the router over the phone's own network: your
     Tailscale/VPN app (use the router's 100.x address) or home WiFi
     (`http://192.168.1.1:8099`).
4. **Scan QR code from the router** (or type the address and token), then
   **Connect**.
5. Allow notifications.

Advanced: a Tailscale auth key still works instead of signing in, e.g. for a
tailnet you manage with tags.

## Router command line

```sh
doorman list                     # devices (JSON)
doorman approve|block MAC
doorman pause|resume MAC
doorman rename MAC "Living room TV"
doorman forget MAC
doorman enforce on|off           # protection
doorman pair                     # details for the app
doorman info                     # router status (JSON)
doorman revert                   # undo the last unconfirmed change now
doorman doctor                   # can this router run Doorman? what to fix
doorman doctor --report          # one line for docs/ROUTERS.md
doorman bufferbloat              # lag-under-load test (about 30 s)
doorman small on|off|auto        # small-router mode
doorman users                    # people; add NAME ROLE, set ID ROLE, del ID
                                 # ROLE: admin, helper, viewer, or permissions like devices+guest
doorman log                      # activity log
doorman undo ID                  # undo a change from the log
```

**Small-router mode** turns on by itself on routers with 128 MB RAM or less,
or under 2 MB free flash (`doorman small on|off` to choose yourself). It
checks connection health every 5 minutes instead of every minute, keeps 12
hours of history instead of 48, keeps fewer events, polls for devices less
often, limits the API to 4 parallel requests, and switches off the speed
test, the bufferbloat test (a small router's CPU can't load the line fully,
so the result would be wrong) and data-usage counting (nlbwmon).

**Emergency off** (every device gets internet again): `doorman enforce off`,
or `/etc/init.d/doorman stop` (stopping the service removes its rules).

## API

`http://<router>:8099/cgi-bin/api?a=<action>`, header
`Authorization: Bearer <token>` (the owner's, or a person's from `doorman users add`; each person may only do what the owner allowed). Reads are GET; changes are POST with a JSON
body. Actions that return `confirm_within` must be followed by `a=confirm`,
or the router undoes them.

| Area | Actions |
|---|---|
| Status / events | `info`, `router_status` (`full=1` adds the busiest programs), `events&since=N`, `wait&since=N` (long-poll), `confirm`, `health&hours=24&minutes=180` |
| Devices | `list`, `speed`, `usage`, `approve`, `block`, `forget`, `rename`, `device_move` (`from`, `to`), `device_set` (`paused`, `schedule`, `name`, `speed`, `kind`), `offload_off`, `enforce`, `wake` |
| WiFi | `wifi` (`reveal=1` includes passwords), `wifi_set`, `radio_set`, `wifi_restart`, `guest_setup`, `guest_rotate`, `guest_enable`, `wifikeys` (`reveal=1`), `wifikeys_set` (`net`, `on`), `wifikey_add` (`net`, `name`, `hours`, `key`, `from_first`: the hours start at the first join, `band`: `2g` or `5g`, or empty for all), `wifikey_set` (`id`, `band`), `visits_clear`, `wifikey_del` (`id`), `wifi_profile`, `wifi_adopt` |
| Family | `family`, `family_add`, `family_set`, `family_del`, `bonus`, `ask_set`, `ask_answer`, `online` |
| Outages, reports | `outages`, `outages_set`, `outages_clear`, `wan_reconnect`, `push`, `push_set`, `push_test`, `telegram_link`, `telegram_look`, `discord_link`, `discord_look`, `weekly`, `ports`, `ports_scan` |
| Ports | `jacks` (`fast=1` skips the search for the port to the main router), `jack_set` (`name`, `on`, `job`, `vlan`, `limit`), `jack_restart`, `jack_blink`, `switch_set` (`loop`, `igmp`, `mirror`, `trunks`, `uplink`) |
| DNS | `dns`, `dns_set` (`provider`, `encrypted`) |
| Internet only, casting | `only_wifi` (restarts the WiFi once), `cast`, `cast_set` (`networks`); `approve` and `device_set` take `only`; `forward_add` and `forward_set` take `hours` (0 = always) |
| Holiday, guard, programs | `holiday`, `holiday_set` (`on`, `until`), `watch`, `odd_set` (`on`, `macs`), `dhcp_watch_set` (`on`, or `mac` and `ok`), `dhcp_look`, `night_channel`, `night_channel_set` (`on`), `services`, `service_act` (`id`, `action`), `walk` (a code for `walk_look` and `walk_data`) |
| VPN for a network, bill | `network_vpn` (`name`, `vpn`: the id of a profile, or null), `bill` (`back=1`: the month before), `bill_set` (`set`: `amount`, `currency`, `day` 1 to 28, `same` in percent, `people` with `name` and `macs`) |
| Device pages, plugs, downloads | `page_look` (`mac`), `page_open` (`mac`, `port`; only over Tailscale), `page_close` (`port`), `smart`, `smart_find`, `smart_turn` (`mac`, `part`, `on`, `level`), `smart_timer` (`minutes`, 0 ends it), `smart_rule_add` (`time`, `days`, 0 = Sunday), `smart_rule_del`, `smart_forget`, `loads`, `load_add` (`url`, `path`, `name`), `load_stop`, `load_del` |
| Dynamic DNS | `ddns`, `ddns_set` |
| LAN | `lan`, `lan_set`, `fixed_add`, `fixed_del`, `forward_add`, `forward_set`, `forward_del` |
| Router | `reboot`, `leds`, `led_set`, `lights`, `port_lights`, `luci_session`, `terminal` (`key`: a public SSH key for one session), `firmware`, `firmware_upgrade`, `firmware_log`, `backup`, `restore`, `install` |
| People / log | `whoami`, `users`, `user_add` (owner), `user_set` (owner), `user_del` (owner), `log`, `undo` |
| Diagnostics | `syslog&n=500`, `ping`, `traceroute`, `speedtest`, `speeds`, `speeds_set` (`on`, `time`, `clear`), `doctor`, `bloat` (last result), `bloat_test`, `sqm`, `sqm_set` (`enabled`, `download`, `upload` in kbit/s) |

## Limits

- Devices behind a second router in NAT mode appear as that router only.
- WiFi clients on the same access point can still reach each other inside
  the WiFi chip; internet and wired traffic are blocked.
- A phone that changes its random MAC shows up as a new device. Doorman suggests
  which one it was and moves its settings with one tap, but only when you say so.
- Ethernet port lights: switched as normal LEDs where the kernel exposes
  them; on MediaTek MT7531 switches via `mdio-tools` (experimental).
- The upload speed test needs `curl` on the router.

## Building

Tools: Go 1.27+, `gomobile`, JDK 17, Android SDK + NDK, Gradle 8.11.

```powershell
# Tailscale library (.aar)
go install golang.org/x/mobile/cmd/gomobile@latest
cd tsbridge
gomobile init
gomobile bind -target=android/arm64 -androidapi 26 -ldflags="-s -w" -o ..\android\app\libs\tsbridge.aar .

# App: one build per store
cd ..\android
.\gradlew.bat assembleGithubRelease   # updates itself, carries the router package
.\gradlew.bat assembleFdroidRelease   # updated by F-Droid, downloads the router package
# APKs: android\app\build\outputs\apk\<github|fdroid>\release\
```

The GitHub build bundles the router packages of the same version from
`dist/packages/` (build those first, see below); without them it downloads
them from the release, like the F-Droid build.

Set `sdk.dir` in `android/local.properties` (not committed).

**Router package** (`openwrt/doorman/Makefile`, architecture-independent):
use the official OpenWrt SDK with this repo's `openwrt/` folder as a feed.

```sh
echo "src-link doorman /path/to/doorman/openwrt" >> feeds.conf.default
./scripts/feeds update base doorman && ./scripts/feeds install doorman
make defconfig && make package/doorman/compile
# bin/packages/*/doorman/: .apk with a 25.x SDK, .ipk with a 23.05/24.10 SDK
```

The release build is signed with the debug key so it installs without a
keystore; use your own signing config for anything beyond personal use.

## iPhone app (test version)

`Doorman-iPhone.ipa` on the [releases page](https://github.com/darsaliq00/doorman/releases/latest)
needs iOS 16 or newer. It isn't in the App Store, and so far it has only run in
the iOS simulator (the screenshots come from there), so expect rough edges and
please [report them](https://github.com/darsaliq00/doorman/issues).

The file is unsigned: an iPhone only installs it after it is signed with an
Apple ID, which SideStore, AltStore or Sideloadly do for you. With a free Apple
ID the app stops opening after 7 days until it is signed again.

While the app is closed, its alerts can come late.

GitHub Actions builds it from `ios/` (workflow **iOS**, `.github/workflows/ios.yml`).

## Credits

- [Tailscale](https://tailscale.com) (`tsnet`, BSD-3-Clause) for the private connection.
- Device maker names: derived from Wireshark's `manuf` list
  (`android/app/src/main/assets/oui.tsv`, GPL-2.0-or-later).
- [ZXing / zxing-android-embedded](https://github.com/journeyapps/zxing-android-embedded) (Apache-2.0) for QR codes.
- [Termux](https://github.com/termux/termux-app) (`terminal-view` and `terminal-emulator`, Apache-2.0)
  for the terminal.

## Community

**[Join the Doorman Discord](https://discord.gg/4DKrTpKwc5)** for help, ideas and
news. It's the main place to talk about Doorman. There is also a
[Telegram group](https://t.me/+7fkhOTq1YRUyNWU1).

Please report bugs as a [GitHub issue](https://github.com/darsaliq00/doorman/issues).
Look through a diagnostics file before you post it in a chat.

## Support

Doorman is free and open source. If it saves you time, support development:

<a href="https://payments.cashfree.com/forms/supportdoorman">
  <img src="https://img.shields.io/badge/Donate_from_India-UPI_%7C_Cards_%7C_Netbanking-6933D3?style=for-the-badge" alt="Donate from India: UPI, cards, netbanking (Cashfree)" height="41">
</a>
&nbsp;
<a href="https://buymeacoffee.com/darsaliq00">
  <img src="https://cdn.buymeacoffee.com/buttons/v2/default-yellow.png" alt="Buy Me A Coffee" height="41" width="174">
</a>

India: UPI, cards and netbanking through Cashfree. Other countries: Buy Me a Coffee.

### Thanks

- **Ben**, supporter: suggested the fingerprint app lock and an easier-to-find
  support link, and his diagnostics led to the fix for one WiFi name on routers
  without 802.11v.

## License

Copyright (C) 2026 Mohammad Saliq ([darsaliq00](https://github.com/darsaliq00)).

Doorman is free software under the [GNU General Public License v3.0 or later](LICENSE).
You may use, study, change and share it. If you distribute it or a modified
version, you must publish your source under the same license, keep the
copyright notices, and keep the attribution "Based on Doorman by Mohammad
Saliq" in the app's About screen and your README (an additional term under
GPLv3 section 7(b); see [NOTICE](NOTICE)).

## OpenWrt APK feed

See the [signed feed guide](docs/openwrt-feed.md) for the OpenWrt 25.12
package build, key setup, installation and upstream submission checklist.
Use the existing release downloads until a verified feed key is published.
