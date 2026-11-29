import { useCallback, useEffect, useRef, useState } from 'react';
import { updateRiderLocation } from '../services/riderService';

const SEND_EVERY_MS = 10000; // one update per 10 seconds is plenty for a map and easy on the rider's battery and data

// Shares this device's position for one delivery while `sharing` is true. A rider who stands still still reports (heartbeat),
// the screen is kept awake where the browser allows it, and everything stops on unmount or when the rider taps Stop.
// Browsers pause web pages in the background, so the rider must keep this page open: the UI says so.
export function useShareLocation(orderId) {
  const key = `share-location-${orderId}`;
  const [sharing, setSharing] = useState(() => { try { return sessionStorage.getItem(key) === '1'; } catch { return false; } });
  const [error, setError] = useState('');
  const [lastSentAt, setLastSentAt] = useState(null);

  const remember = useCallback((on) => { try { on ? sessionStorage.setItem(key, '1') : sessionStorage.removeItem(key); } catch { /* private mode: fine */ } }, [key]);
  const start = useCallback(() => {
    if (!('geolocation' in navigator)) { setError('This device or browser cannot share a location.'); return; }
    setError(''); setSharing(true); remember(true);
  }, [remember]);
  const stop = useCallback(() => { setSharing(false); remember(false); }, [remember]);

  useEffect(() => {
    if (!sharing) return undefined;
    let pos = null; let sentAt = 0; let wake = null; let gone = false;

    const send = async () => {
      if (!pos || gone) return;
      sentAt = Date.now();
      try {
        await updateRiderLocation(orderId, pos.latitude, pos.longitude, pos.accuracy ?? null);
        if (!gone) { setLastSentAt(new Date()); setError(''); }
      } catch (e) {
        // 55000 = the order is no longer out for delivery, P0002 = not my delivery any more: sharing has no purpose, stop quietly.
        if (e?.code === '55000' || e?.code === 'P0002') { if (!gone) { setSharing(false); remember(false); } }
        else if (!gone) setError('Could not send your location. Check your connection; trying again.');
      }
    };
    const watchId = navigator.geolocation.watchPosition(
      (p) => { pos = p.coords; if (Date.now() - sentAt >= SEND_EVERY_MS) send(); },
      (err) => {
        if (err.code === 1) { setError('Location permission was denied. Allow location for this site in your browser settings, then tap Share again.'); setSharing(false); remember(false); }
        else setError('Cannot get a GPS position right now (poor signal?). Still trying.');
      },
      { enableHighAccuracy: true, maximumAge: 5000, timeout: 20000 },
    );
    const heartbeat = setInterval(() => { if (Date.now() - sentAt >= SEND_EVERY_MS) send(); }, SEND_EVERY_MS);

    const holdScreen = async () => { try { wake = await navigator.wakeLock?.request('screen'); } catch { /* not supported or refused: fine */ } };
    holdScreen();
    const onVisible = () => { if (document.visibilityState === 'visible') holdScreen(); };
    document.addEventListener('visibilitychange', onVisible);

    return () => {
      gone = true;
      navigator.geolocation.clearWatch(watchId);
      clearInterval(heartbeat);
      document.removeEventListener('visibilitychange', onVisible);
      try { wake?.release(); } catch { /* already released */ }
    };
  }, [sharing, orderId, remember]);

  return { sharing, error, lastSentAt, start, stop };
}
