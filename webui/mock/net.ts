// The pretend router's WiFi and internet side, for the WiFi and Internet
// pages. Made up for development; shapes match router/doorman/wifi.uc,
// internet.uc, failover.uc, bloat.uc and diag.uc.

type Who = { role: 'owner' | 'admin' | 'viewer' };
type Reply = [number, unknown];

const now = () => Math.floor(Date.now() / 1000);

/** A change waiting for confirmation (core.uc's rollback), as its undo time. */
export let pendingUntil = 0;
let undo: (() => void) | null = null;

function apply(change: () => void): Reply {
  if (pendingUntil > now()) return [200, { error: 'another change is waiting for confirmation' }];
  const before = JSON.stringify(state);
  change();
  pendingUntil = now() + 90;
  undo = () => Object.assign(state, JSON.parse(before));
  setTimeout(() => { if (pendingUntil && pendingUntil <= now() + 1) { undo?.(); pendingUntil = 0; } }, 90_000);
  return [200, { ok: true, confirm_within: 90 }];
}

const client = (mac: string, signal: number, rx: number, tx: number) => ({ mac, signal, rx_rate: rx, tx_rate: tx, inactive: 200 });

const state = {
  radios: [
    { id: 'radio0', band: '2g', channel: '6', live_channel: 6, htmode: 'HE20', txpower: '20', country: 'IN', enabled: true, up: true },
    { id: 'radio1', band: '5g', channel: 'auto', live_channel: 36, htmode: 'HE80', txpower: '', country: 'IN', enabled: true, up: true },
  ],
  networks: [
    { id: 'default_radio0', ssid: 'Mehta Home', radio: 'radio0', network: 'lan', encryption: 'sae-mixed', key: 'mango-rain-4821', hidden: false, enabled: true, isolate: false, guest: false, ifname: 'phy0-ap0',
      clients: [client('dc:a6:32:08:4c:aa', -71, 6000, 65000), client('3c:22:fb:91:0d:5e', -58, 58500, 72200)] },
    { id: 'wifinet0', ssid: 'Mehta Home 5G', radio: 'radio1', network: 'lan', encryption: 'sae-mixed', key: 'mango-rain-4821', hidden: false, enabled: true, isolate: false, guest: false, ifname: 'phy1-ap0',
      clients: [client('f0:18:98:4b:7e:13', -54, 480300, 432400)] },
  ] as any[],
  guest: { exists: false, ssid: 'Mehta Guest', key: 'welcome-2026', enabled: false, off_at: 0 },
  wan: { proto: 'pppoe', disabled: false, username: 'jio2291847', has_password: true, ipaddr: '100.71.18.204', netmask: '', gateway: '100.64.0.1', dns: '', device: 'pppoe-wan', up: true, uptime: 3 * 86400, address: '100.71.18.204', via: '103.234.136.18', pppoe_ok: true },
  failover: { on: false, device: '' },
  sqm: { installed: true, configured: true, id: 'eth1', enabled: true, interface: 'pppoe-wan', interface_ok: true, running: true, download: 27000, upload: 27000, qdisc: 'cake', script: 'piece_of_cake.qos' },
  bloat: null as any,
};

function guestNets(reveal: boolean) {
  if (!state.guest.exists) return [];
  return state.radios.map((r) => ({
    id: 'guest_' + r.id, ssid: state.guest.ssid, radio: r.id, network: 'guest', encryption: 'sae-mixed',
    key: reveal ? state.guest.key : null, hidden: false, enabled: state.guest.enabled, isolate: true, guest: true,
    ifname: state.guest.enabled ? r.id + '-guest' : '', clients: state.guest.enabled ? [client('7a:11:02:4d:e0:19', -63, 24000, 39000)] : [],
  }));
}

function wifi(reveal: boolean) {
  const nets = state.networks.map((n) => ({ ...n, key: reveal ? n.key : null }));
  return {
    radios: state.radios,
    networks: [...nets, ...guestNets(reveal)],
    guest: { exists: state.guest.exists, enabled: state.guest.exists && state.guest.enabled, subnet: state.guest.exists ? '192.168.50.1' : '', networks: guestNets(reveal), off_at: state.guest.off_at },
  };
}

const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

export async function netAction(a: string, post: boolean, who: Who, body: () => Promise<any>, q: URLSearchParams): Promise<Reply | null> {
  const writes = ['wifi_set', 'radio_set', 'guest_setup', 'guest_enable', 'wan_set', 'failover_set', 'sqm_set', 'speedtest', 'bloat_test', 'confirm'];
  if (writes.includes(a)) {
    if (!post) return [405, { error: 'use POST' }];
    if (who.role === 'viewer') return [403, { error: 'view only: ask the owner to make this change' }];
  }
  switch (a) {
    case 'wifi':
      if (q.get('reveal') === '1' && who.role === 'viewer') return [403, { error: 'view only: ask the owner to make this change' }];
      return [200, wifi(q.get('reveal') === '1')];
    case 'internet':
      return [200, { how: 'wan', online: state.wan.up, mode: { mode: 'router', can_restore: false, wan_device: 'wan', dhcp_server: true }, wifi: { on: false, up: false }, wan: { ...state.wan, password: undefined } }];
    case 'failover':
      return [200, {
        supported: true, on: state.failover.on, active: state.failover.on ? 'main' : null, since: now() - 7200,
        main: { up: true, ok: true, address: '100.71.18.204' },
        backup: state.failover.on ? { device: state.failover.device, up: true, ok: true, address: '192.168.8.104' } : null,
        candidates: [{ device: 'lan1', kind: 'port', link: false }, { device: 'lan3', kind: 'port', link: true }, { device: 'lan4', kind: 'port', link: false }],
        vlan: false,
      }];
    case 'sqm': return [200, state.sqm];
    case 'bloat': return [200, state.bloat ? { ...state.bloat, sqm: state.sqm } : { none: true, sqm: state.sqm }];
    case 'confirm':
      if (!pendingUntil) return [200, { ok: true, nothing: true }];
      pendingUntil = 0; undo = null;
      return [200, { ok: true }];
    case 'speedtest':
      await sleep(5000);
      return [200, { down_bps: 31_200_000 + Math.round(Math.random() * 2e6), up_bps: 28_400_000, upload_needs: null, ping_ms: 17.8, loss: 0, time: now() }];
    case 'bloat_test': {
      await sleep(6000);
      const r = {
        time: now(), idle_ms: 17.4,
        down: { ms: 31.2, max_ms: 44, increase_ms: 13.8, grade: 'A', bps: 26_100_000 },
        up: { ms: 38.9, max_ms: 51, increase_ms: 21.5, grade: 'B', bps: 25_800_000 },
        upload_needs: null, grade: 'B', suggest: null, autorate_tip: null,
        note: state.sqm.enabled ? 'SQM is on, so speeds shown are the shaped speeds.' : null,
      };
      state.bloat = r;
      return [200, r];
    }
  }
  if (!writes.includes(a)) return null;
  const b = await body();
  switch (a) {
    case 'wifi_set': {
      const n = state.networks.find((x) => x.id === b.id);
      if (!n) return [200, { error: 'unknown network' }];
      if ('ssid' in b && !(b.ssid.length >= 1 && b.ssid.length <= 32)) return [200, { error: 'name must be 1-32 characters' }];
      if ('key' in b && !(b.key.length >= 8 && b.key.length <= 63)) return [200, { error: 'password must be 8-63 characters' }];
      return apply(() => { for (const k of ['ssid', 'key', 'hidden', 'enabled']) if (k in b) n[k] = b[k]; });
    }
    case 'radio_set': {
      const r = state.radios.find((x) => x.id === b.id) as any;
      if (!r) return [200, { error: 'unknown radio' }];
      return apply(() => { for (const k of ['channel', 'htmode', 'txpower', 'enabled']) if (k in b) r[k] = b[k] == null ? '' : String(b[k]) === 'true' || String(b[k]) === 'false' ? b[k] : String(b[k]); });
    }
    case 'guest_setup':
      if (b.ssid != null && !(b.ssid.length >= 1 && b.ssid.length <= 32)) return [200, { error: 'guest name 1-32 and password 8-63 characters' }];
      if (b.key != null && !(b.key.length >= 8 && b.key.length <= 63)) return [200, { error: 'guest name 1-32 and password 8-63 characters' }];
      return apply(() => {
        state.guest.exists = true;
        if (b.ssid != null) state.guest.ssid = b.ssid;
        if (b.key != null) state.guest.key = b.key;
        state.guest.enabled = b.enabled ?? true;
        state.guest.off_at = state.guest.enabled && +b.hours > 0 ? now() + b.hours * 3600 : 0;
      });
    case 'guest_enable':
      if (!state.guest.exists) return [200, { error: 'guest network not set up' }];
      return apply(() => { state.guest.enabled = !!b.on; if (!b.on) state.guest.off_at = 0; });
    case 'wan_set': {
      const f = b.set ?? {};
      if (!['dhcp', 'pppoe', 'static'].includes(f.proto)) return [200, { error: 'pick automatic, PPPoE or fixed address' }];
      if (f.proto === 'pppoe' && !String(f.username ?? '').trim()) return [200, { error: 'PPPoE needs the user name from your ISP' }];
      if (f.proto === 'static' && (!f.ipaddr || !f.gateway)) return [200, { error: 'a fixed address needs the address, netmask and gateway from your ISP' }];
      return apply(() => {
        state.wan.proto = f.proto;
        state.wan.username = f.proto === 'pppoe' ? f.username : '';
        state.wan.ipaddr = f.proto === 'static' ? f.ipaddr : state.wan.ipaddr;
        state.wan.gateway = f.proto === 'static' ? f.gateway : state.wan.gateway;
        state.wan.dns = f.dns ?? '';
      });
    }
    case 'failover_set': {
      const f = b.set ?? {};
      if (f.on && !f.device && !state.failover.device) return [200, { error: 'pick what the second connection is plugged into, or set up internet over WiFi first' }];
      return apply(() => { state.failover = { on: !!f.on, device: f.on ? f.device ?? state.failover.device : '' }; });
    }
    case 'sqm_set':
      return apply(() => {
        state.sqm.enabled = b.enabled !== false;
        if (b.download) state.sqm.download = +b.download;
        if (b.upload) state.sqm.upload = +b.upload;
        state.sqm.running = state.sqm.enabled;
      });
  }
  return null;
}
