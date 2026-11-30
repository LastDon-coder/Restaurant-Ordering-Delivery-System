import L from 'leaflet';
import 'leaflet/dist/leaflet.css';
import { useEffect, useRef, useState } from 'react';

// Map of the restaurant and the online riders around it.
//   - With VITE_GOOGLE_MAPS_BROWSER_KEY set (a key restricted to this site's address) it is a Google map.
//   - Without it, or if Google refuses to load, the same data is drawn on OpenStreetMap, so the page always works.
const BROWSER_KEY = import.meta.env.VITE_GOOGLE_MAPS_BROWSER_KEY;
const COLOR = { available: '#1a8f4c', busy: '#d98a00', on_delivery: '#2563eb' };

let googlePromise = null;
function loadGoogle() {
  if (!BROWSER_KEY) return Promise.reject(new Error('no key'));
  if (googlePromise) return googlePromise;
  googlePromise = new Promise((resolve, reject) => {
    window.gm_authFailure = () => { googlePromise = null; reject(new Error('Google rejected the key')); };
    const s = document.createElement('script');
    s.src = `https://maps.googleapis.com/maps/api/js?key=${encodeURIComponent(BROWSER_KEY)}&v=weekly&loading=async&libraries=marker`;
    s.async = true;
    s.onerror = () => { googlePromise = null; reject(new Error('Google Maps did not load')); };
    s.onload = async () => {
      try { await window.google.maps.importLibrary('maps'); await window.google.maps.importLibrary('marker'); resolve(window.google.maps); }
      catch (e) { googlePromise = null; reject(e); }
    };
    document.head.appendChild(s);
  });
  return googlePromise;
}

const dot = (color, label) => {
  const d = document.createElement('div');
  d.className = 'rmap-dot'; d.style.background = color; d.title = label; d.setAttribute('aria-label', label);
  return d;
};

function GoogleView({ restaurant, riders, onFail }) {
  const box = useRef(null); const state = useRef({ map: null, markers: [] });
  const [ready, setReady] = useState(false);
  useEffect(() => {
    let dead = false;
    loadGoogle().then((maps) => {
      if (dead || !box.current) return;
      state.current.map = new maps.Map(box.current, { center: { lat: restaurant.lat, lng: restaurant.lng }, zoom: 14, mapId: 'DEMO_MAP_ID', streetViewControl: false, mapTypeControl: false });
      state.current.restaurant = new maps.marker.AdvancedMarkerElement({ map: state.current.map, position: { lat: restaurant.lat, lng: restaurant.lng }, title: restaurant.name, content: dot('#b4451f', `${restaurant.name} (restaurant)`) });
      setReady(true);
    }).catch((e) => { if (!dead) onFail(e); });
    return () => { dead = true; state.current.markers.forEach((m) => { m.map = null; }); if (state.current.restaurant) state.current.restaurant.map = null; state.current = { map: null, markers: [] }; };
  }, [restaurant.lat, restaurant.lng, restaurant.name, onFail]);
  useEffect(() => {
    const { map } = state.current;
    if (!map) return;
    state.current.markers.forEach((m) => { m.map = null; });
    state.current.markers = riders.map((r) => new window.google.maps.marker.AdvancedMarkerElement({
      map, position: { lat: r.lat, lng: r.lng }, title: `${r.first_name} · ${r.status}`, content: dot(COLOR[r.status] ?? '#666', `${r.first_name} (${r.status})`),
    }));
  }, [riders, ready]);
  return <div ref={box} className="rmap" role="img" aria-label="Map of your restaurant and nearby riders" />;
}

function LeafletView({ restaurant, riders }) {
  const box = useRef(null); const state = useRef({ map: null, layer: null });
  useEffect(() => {
    const m = L.map(box.current).setView([restaurant.lat, restaurant.lng], 14);
    L.tileLayer('https://tile.openstreetmap.org/{z}/{x}/{y}.png', { maxZoom: 19, attribution: '&copy; <a href="https://www.openstreetmap.org/copyright">OpenStreetMap</a> contributors' }).addTo(m);
    L.marker([restaurant.lat, restaurant.lng], { title: restaurant.name, keyboard: false, icon: L.divIcon({ className: 'rmap-leaflet', html: `<span class="rmap-dot" style="background:#b4451f"></span>`, iconSize: [18, 18], iconAnchor: [9, 9] }) }).addTo(m);
    state.current = { map: m, layer: L.layerGroup().addTo(m) };
    setTimeout(() => m.invalidateSize(), 0);
    return () => { m.remove(); state.current = { map: null, layer: null }; };
  }, [restaurant.lat, restaurant.lng, restaurant.name]);
  useEffect(() => {
    const { layer } = state.current;
    if (!layer) return;
    layer.clearLayers();
    riders.forEach((r) => L.marker([r.lat, r.lng], { title: `${r.first_name} · ${r.status}`, keyboard: false,
      icon: L.divIcon({ className: 'rmap-leaflet', html: `<span class="rmap-dot" style="background:${COLOR[r.status] ?? '#666'}"></span>`, iconSize: [18, 18], iconAnchor: [9, 9] }) }).addTo(layer));
  }, [riders]);
  return <div ref={box} className="rmap" role="img" aria-label="Map of your restaurant and nearby riders" />;
}

export default function RidersMap(props) {
  const [googleFailed, setGoogleFailed] = useState(!BROWSER_KEY);
  return (
    <div>
      {googleFailed ? <LeafletView {...props} /> : <GoogleView {...props} onFail={(e) => { console.error(e); setGoogleFailed(true); }} />}
      <p className="muted small rmap-key">
        <span className="rmap-dot" style={{ background: '#b4451f' }} /> Restaurant · <span className="rmap-dot" style={{ background: COLOR.available }} /> Available ·{' '}
        <span className="rmap-dot" style={{ background: COLOR.busy }} /> Busy · <span className="rmap-dot" style={{ background: COLOR.on_delivery }} /> On delivery
      </p>
    </div>
  );
}
