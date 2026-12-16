import { Laptop, DeviceMobile, Television, Cpu, Question, HardDrives, Printer, SpeakerHifi, type Icon } from '@phosphor-icons/react';
import { get, type Device, type DeviceList, type Speed, type NetMap, type MapLink, type Info } from './api';
import { useShared } from './live';

// The data behind Devices, Home and the map, shared between them.
export const useInfo = () => useShared<Info>('info', () => get<Info>('info'), 10000);
export const useDevices = () => useShared<DeviceList>('list', () => get<DeviceList>('list'), 5000);
export const useSpeed = (every = 2000) => useShared<Speed>('speed', () => get<Speed>('speed'), every);
/** false when the router's Doorman is too old to say where devices are connected; null until loaded. */
export const useNetMap = () => useShared<NetMap | false>('netmap', async () => {
  try { return await get<NetMap>('netmap'); } catch { return false; }
}, 15000);

// A guess from the name, only to pick an icon (same words as the phone app).
export function deviceIcon(d: Pick<Device, 'name' | 'hostname'>): Icon {
  const n = (d.name + ' ' + d.hostname).toLowerCase();
  if (/iphone|android|oneplus|galaxy|vivo|redmi|realme|oppo|pixel|phone|poco|samsung|tab|xiaomi|apple/.test(n)) return DeviceMobile;
  if (/\btv\b|tv$|webos|bravia|chromecast|firestick|roku|tcl|hisense/.test(n)) return Television;
  if (/laptop|desktop|\bpc\b|macbook|ubuntu|windows|lenovo|dell|thinkpad|asus/.test(n)) return Laptop;
  if (/printer|laserjet|deskjet|epson|brother|canon/.test(n)) return Printer;
  if (/echo|speaker|sonos|homepod|nest/.test(n)) return SpeakerHifi;
  if (/esp|espressif|tasmota|shelly|sonoff|tuya|wlan0|raspberry|^\s*\d{6,}/.test(n)) return Cpu;
  if (/openwrt|router|jio|arcadyan|tp-link|netgear/.test(n)) return HardDrives;
  return Question;
}

export type Status = { key: 'pending' | 'blocked' | 'paused' | 'bedtime' | 'online' | 'offline'; label: string; tone: 'wait' | 'bad' | 'muted' | 'ok' | 'off' };

export function status(d: Device): Status {
  if (d.state === 'pending') return { key: 'pending', label: 'Waiting', tone: 'wait' };
  if (d.state === 'blocked') return { key: 'blocked', label: 'Blocked', tone: 'bad' };
  if (d.paused) return { key: 'paused', label: 'Paused', tone: 'muted' };
  if (d.paused_now) return { key: 'bedtime', label: 'Bedtime', tone: 'muted' };
  return d.online ? { key: 'online', label: 'Online', tone: 'ok' } : { key: 'offline', label: 'Offline', tone: 'off' };
}

const BAND = { '2g': '2.4 GHz', '5g': '5 GHz', '6g': '6 GHz' } as const;

/** Where a device is connected, in words: "Cable, LAN 2", "WiFi 5 GHz", "Via Upstairs". */
export function connection(l: MapLink | undefined, map: NetMap | null | undefined): string {
  if (!l) return '';
  if (l.via === 'wired') return l.port ? `Cable, ${l.port.toUpperCase().replace(/^LAN/, 'LAN ').replace(/^ETH/, 'Port ')}` : 'Cable';
  if (l.via === 'wifi') return `WiFi ${l.band ? BAND[l.band] : ''}`.trim();
  if (l.via === 'mesh') {
    const n = map?.nodes.find((x) => x.mac === l.node);
    return n?.name ? `Via ${n.name}` : 'Via mesh router';
  }
  return '';
}

export function signalWords(dbm: number | undefined) {
  if (dbm == null) return '';
  return dbm >= -55 ? 'Strong signal' : dbm >= -67 ? 'Good signal' : dbm >= -75 ? 'Weak signal' : 'Very weak signal';
}
