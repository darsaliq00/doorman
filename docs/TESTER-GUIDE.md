# Doorman beta: tester guide

Thanks for testing! This takes about 15 minutes. If anything goes wrong,
there's an **emergency off** at the bottom.

## What's in the kit

| File | What |
|---|---|
| `Doorman.apk` | The Android app (posted separately in the group) |
| `router/` | The router agent (copy this to your router) |
| `TESTER-GUIDE.md` | This guide |

## Before you start

1. **Back up your router settings:** LuCI → System → Backup / Flash Firmware →
   **Generate archive**. Keep the file.
2. **Tailscale must be installed on the router** (signing it in happens later,
   in `doorman pair`). If it isn't:
   - OpenWrt 25.x: `apk update && apk add tailscale`
   - OpenWrt 23.05 / 24.10: `opkg update && opkg install tailscale`

## Step 1: install on the router

Open a terminal **in the kit folder** (Windows: right-click the folder →
"Open in Terminal"; Linux/macOS: any terminal). Use your router's address if
it isn't 192.168.1.1.

**Windows** (PowerShell or CMD), two commands, asks the password twice:

```powershell
scp -O -r router root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "sh /tmp/router/install.sh"
```

If scp says `unknown option -- O`, run it without `-O`.

**Linux, macOS, Termux** (one command):

```sh
tar -cf - router | ssh root@192.168.1.1 "mkdir -p /tmp/doorman && tar -xf - -C /tmp/doorman && sh /tmp/doorman/router/install.sh"
```

Don't use the one-command version in Windows PowerShell: it breaks the files
(`tar: invalid tar magic`).

The installer first checks your router (`doorman doctor`). If something
needed is missing it stops and tells you exactly what to install.

The installer approves every device already on your network, so nothing gets
cut off. **Protection starts OFF.**

## Step 2: connect the app

For QR codes, first run `apk add qrencode` (or `opkg install qrencode`).

1. On the router: `doorman pair`. If the router isn't signed in to Tailscale
   yet, it shows a **login QR** first: scan it with your phone camera and log
   in (Google, Microsoft, Apple or GitHub). Then it shows the **pairing QR**.
2. Install `Doorman.apk` on your phone (allow installing from this source).
3. Open Doorman → **1. Sign in with Tailscale** → log in with the **same
   account** as the router → come back to Doorman.
4. **2. Scan QR code from the router** → **Connect**. The first connect takes
   10–30 seconds.
5. Allow notifications.

No auth keys to copy any more.

## Step 3: what to test

Tick what works, note what doesn't:

**Home tab**
- [ ] Shows Online, router model, live speed
- [ ] Connection health fills in after a few minutes
- [ ] Speed test (Home → Speed test)

**Devices tab**
- [ ] Your devices are listed with names/makers
- [ ] Turn **Protect network** ON, then connect a new device (e.g. a phone
      that has never joined) → you get an **alert**, the device has no
      internet → tap **Approve** → it gets internet
- [ ] Pause and resume a device's internet
- [ ] Set a bedtime schedule covering the current time → device goes offline;
      remove it → back online

**WiFi tab**
- [ ] Share with QR → another phone can join by scanning
- [ ] Guest WiFi: set up → join it → internet works, but you can't reach
      your router page or home devices
- [ ] (Optional) change a WiFi name, then change it back

**Router tab**
- [ ] Lights on/off
- [ ] Ping / traceroute
- [ ] Save a backup to your phone
- [ ] Firmware → Check for updates
- [ ] Lag under load → Run test → you get a grade (A+ to F). Post your grade
      and whether SQM was on
- [ ] More → Router check → everything you expect is ✅

**Anywhere**
- [ ] Router settings (top bar) opens **LuCI already logged in**
- [ ] Turn off your phone's WiFi (use mobile data) → the app still works

## How to report a problem

Post in the group:

```
Router: (model)
OpenWrt: (version, e.g. 24.10.2)
Phone: (model, Android version)
What I did:
What happened:
What I expected:
Screenshot: (attach)
```

If it's a router-side problem, also paste the output of:
```sh
doorman doctor
logread -e doorman | tail -30
```

Please also post the line from `doorman doctor --report` once, so your
router goes on the tested-routers list.

## Emergency off

Every device gets internet again:
```sh
doorman enforce off
```
Stop Doorman completely (removes its rules):
```sh
/etc/init.d/doorman stop
```
If a settings change broke something, the router undoes it automatically within
90 seconds. To undo right away: `doorman revert`.

## Uninstall

```sh
sh /usr/share/doorman/uninstall.sh --purge
```

This removes Doorman's rules, files, web server and firewall rule; every
device gets normal internet. Leave out `--purge` to keep the device list.
(Installed before version 2.1? Reinstall first, then run this.)

Thanks for helping! 🙏
