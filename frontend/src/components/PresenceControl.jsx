import { useCallback, useEffect, useRef, useState } from 'react';
import { riderGetPresence, riderSetStatus, riderUpdatePresence } from '../services/dispatchService';
import { friendlyDbError } from '../utils/errors';
import { RiderStatusChip } from './DispatchChip';

const SEND_EVERY_MS = 10000;
const getPosition = () => new Promise((resolve, reject) => {
  if (!('geolocation' in navigator)) { reject(Object.assign(new Error('unsupported'), { code: 0 })); return; }
  navigator.geolocation.getCurrentPosition(
    (p) => resolve({ lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy }), reject,
    { enableHighAccuracy: true, timeout: 15000, maximumAge: 10000 });
});

// The rider's Online / Offline switch. Their position is shared with the restaurants ONLY while they are online (this page
// must stay open); tapping Offline stops sharing and the server deletes the last point.
export default function PresenceControl({ onStatus, refreshKey }) {
  const [presence, setPresence] = useState(null);       // { status, manual_busy }
  const [loadError, setLoadError] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const latest = useRef(null);

  const load = useCallback(async () => {
    try { const p = await riderGetPresence(); setPresence(p); setLoadError(''); onStatus?.(p.status); }
    catch (e) { console.error(e); setLoadError(friendlyDbError(e)); }
  }, [onStatus]);
  useEffect(() => { load(); }, [load, refreshKey]);       // re-check when the rider's jobs change (accepted, delivered...)

  const status = presence?.status ?? 'offline';
  const online = status !== 'offline';

  // While online: remember the freshest GPS fix and send it every 10 seconds.
  useEffect(() => {
    if (!online || !('geolocation' in navigator)) return undefined;
    const watch = navigator.geolocation.watchPosition(
      (p) => { latest.current = { lat: p.coords.latitude, lng: p.coords.longitude, accuracy: p.coords.accuracy }; setError((e) => (e.startsWith('Location') ? '' : e)); },
      () => setError('Location is switched off, so restaurants cannot see you. Turn it back on or go offline.'),
      { enableHighAccuracy: true, maximumAge: 5000, timeout: 20000 },
    );
    const timer = setInterval(async () => {
      if (!latest.current) return;
      try { await riderUpdatePresence(latest.current); }
      catch (e) { if (e.code === '55000') load(); }          // the server switched us offline (e.g. a long signal gap)
    }, SEND_EVERY_MS);
    return () => { navigator.geolocation.clearWatch(watch); clearInterval(timer); };
  }, [online, load]);

  async function change(next) {
    setBusy(true); setError('');
    try {
      let pos = null;
      if (next === 'available' && !online) {
        try { pos = await getPosition(); }
        catch (e) {
          setError(e.code === 1 ? 'Location permission is off. Allow location for this site to go online.'
            : 'We could not find your location. Move to an open area and try again.');
          return;
        }
        latest.current = pos;
      }
      if (next === 'available' && online) { pos = latest.current ?? (await getPosition().catch(() => null)); }   // back from a break
      await riderSetStatus(next, pos);
      await load();
    } catch (e) { console.error(e); setError(friendlyDbError(e)); }
    finally { setBusy(false); }
  }

  if (loadError && !presence) return <p className="field-error" role="alert">{loadError} <button type="button" className="btn btn-small btn-ghost" onClick={load}>Try again</button></p>;
  if (!presence) return <p className="muted" role="status">Checking your status…</p>;

  return (
    <div className="order-card presence">
      <div className="order-head">
        <strong>You are <RiderStatusChip status={status} /></strong>
        <span className="inline-actions">
          {!online && <button type="button" className="btn" disabled={busy} onClick={() => change('available')}>{busy ? 'Going online…' : 'Go online'}</button>}
          {online && status !== 'on_delivery' && !presence.manual_busy && status === 'available' && (
            <button type="button" className="btn btn-small btn-ghost" disabled={busy} onClick={() => change('busy')}>Take a break</button>
          )}
          {online && presence.manual_busy && status === 'busy' && (
            <button type="button" className="btn btn-small" disabled={busy} onClick={() => change('available')}>Back online</button>
          )}
          {online && <button type="button" className="btn btn-small btn-ghost" disabled={busy || status === 'on_delivery' || status === 'busy' && !presence.manual_busy} onClick={() => change('offline')}>Go offline</button>}
        </span>
      </div>
      <p className="muted small">
        {online
          ? 'Restaurants near you can see your first name, status and distance. Keep this page open. Going offline stops sharing and deletes your location.'
          : 'You are not sharing your location and will not get job offers. Go online to receive offers from nearby restaurants.'}
      </p>
      {online && (status === 'busy' && !presence.manual_busy || status === 'on_delivery') && <p className="small">Finish your current delivery before going offline.</p>}
      {error && <p className="field-error" role="alert">{error}</p>}
    </div>
  );
}
