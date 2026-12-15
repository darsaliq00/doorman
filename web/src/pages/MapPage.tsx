import { WarningCircle } from '@phosphor-icons/react';
import { get, type Info } from '../api';
import { Shell } from '../Shell';
import { NetMap } from '../map/NetMap';
import { useDevices, useSpeed, useNetMap } from '../devices';
import { useShared } from '../live';
import { routerName } from '../state';
import { go } from '../route';

export const useInfo = () => useShared<Info>('info', () => get<Info>('info'), 10000);

export function MapPage() {
  const list = useDevices();
  const speed = useSpeed();
  const netmap = useNetMap();
  const info = useInfo();
  const devices = list.data?.devices ?? [];
  const offline = devices.filter((d) => !d.online).length;
  const pending = devices.filter((d) => d.state === 'pending').length;

  return (
    <Shell title="Network map" waiting={pending} right={<a class="btn quiet small" href="#/devices">All devices</a>}>
      {list.error && !list.data ? (
        <div class="panel empty" role="alert">
          <WarningCircle size={24} />
          <h3>Can’t load the map</h3>
          <p>{list.error}</p>
          <button class="btn quiet small" onClick={() => void list.refresh()}>Try again</button>
        </div>
      ) : (
        <div class="map-page">
          <div class="panel map-panel">
            {list.data && netmap.data != null
              ? <NetMap interactive devices={devices} map={netmap.data || null} rates={speed.data?.bps ?? {}} up={info.data?.wan.up ?? true}
                  routerName={routerName.value || 'Router'} onDevice={(mac) => go('devices', mac)} onMore={() => go('devices')} />
              : <span class="skel" style={{ width: '100%', height: '100%' }} />}
          </div>
          <div class="map-notes">
            <p><span class="key down" />Download <span class="key up" />Upload. More dots, faster: busier.</p>
            <p>Thick line: cable. Thin: WiFi. Dashed: a mesh router. Drag to move, scroll or pinch to zoom, double click to fit. Click a device to open it.</p>
            {list.data && netmap.data === false && <p>Update Doorman on the router to see which devices use a cable, WiFi or a mesh router.</p>}
            {offline > 0 && <p><a href="#/devices">{offline} devices offline</a> aren’t on the map.</p>}
          </div>
        </div>
      )}
    </Shell>
  );
}
