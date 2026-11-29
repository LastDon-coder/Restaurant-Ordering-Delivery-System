import L from 'leaflet';
import 'leaflet/dist/leaflet.css';
import { useCallback, useEffect, useRef, useState } from 'react';
import { useRealtimeRefresh } from '../hooks/useRealtimeRefresh';
import { getOrderLocation } from '../services/trackingService';
import LiveBadge from './LiveBadge';

const STALE_AFTER_S = 120;

function ago(seconds) {
  if (seconds < 10) return 'just now';
  if (seconds < 60) return `${seconds} seconds ago`;
  const m = Math.floor(seconds / 60);
  return `${m} minute${m === 1 ? '' : 's'} ago`;
}

// Map of the rider's latest position (OpenStreetMap tiles via Leaflet). Loaded lazily so Leaflet stays out of the main bundle.
// The point arrives through Supabase Realtime (RLS decides who may receive it) and is re-read with the normal query.
export default function TrackingMap({ orderId }) {
  const [loc, setLoc] = useState(null);
  const [loaded, setLoaded] = useState(false);
  const [now, setNow] = useState(() => Date.now());
  const box = useRef(null); const map = useRef(null); const marker = useRef(null); const circle = useRef(null);

  const load = useCallback(async () => {
    try { setLoc(await getOrderLocation(orderId)); } catch (e) { console.error(e); } finally { setLoaded(true); }
  }, [orderId]);
  useEffect(() => { load(); }, [load]);
  const live = useRealtimeRefresh([{ table: 'delivery_locations', filter: `order_id=eq.${orderId}` }], load, { liveEveryMs: 30000, offlineEveryMs: 10000 });
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 5000); return () => clearInterval(t); }, []);

  const hasLoc = Boolean(loc);
  useEffect(() => {                                       // create the map the first time a point exists, tear it down on unmount
    if (!hasLoc || !box.current || map.current) return undefined;
    const m = L.map(box.current, { zoomControl: true, attributionControl: true }).setView([loc.lat, loc.lng], 16);
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', { maxZoom: 19, attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors' }).addTo(m);
    marker.current = L.marker([loc.lat, loc.lng], {
      icon: L.divIcon({ className: 'rider-marker', html: '<span></span>', iconSize: [24, 24], iconAnchor: [12, 12] }),
      keyboard: false, title: 'Your rider',
    }).addTo(m);
    circle.current = L.circle([loc.lat, loc.lng], { radius: 0, weight: 1, opacity: 0.4, fillOpacity: 0.08 }).addTo(m);
    map.current = m;
    setTimeout(() => m.invalidateSize(), 0);
    return undefined;
  }, [hasLoc, loc]);
  useEffect(() => () => { map.current?.remove(); map.current = null; marker.current = null; circle.current = null; }, []);

  useEffect(() => {                                       // move the marker; follow the rider only if they would leave the view
    if (!loc || !map.current) return;
    const p = [loc.lat, loc.lng];
    marker.current.setLatLng(p);
    circle.current.setLatLng(p).setRadius(loc.accuracy_m && loc.accuracy_m < 500 ? loc.accuracy_m : 0);
    if (!map.current.getBounds().contains(p)) map.current.panTo(p);
  }, [loc]);

  const age = loc ? Math.max(0, Math.round((now - new Date(loc.updated_at).getTime()) / 1000)) : null;
  return (
    <div className="tracking">
      <div className="order-head"><h2>Track your rider</h2><LiveBadge status={live} /></div>
      {loaded && !loc && <p className="muted">Your rider hasn&apos;t shared a live location yet. This map appears as soon as they do.</p>}
      {hasLoc && (
        <>
          <div ref={box} className="tracking-map" role="img" aria-label="Map showing your rider's latest position" />
          <p className="small">Updated {ago(age)}{age > STALE_AFTER_S ? ' · the rider may be out of signal, showing their last known position' : ''}</p>
        </>
      )}
    </div>
  );
}
