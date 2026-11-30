import { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { Link } from 'react-router-dom';
import AddressSearch from '../components/AddressSearch';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { Stars } from '../components/Stars';
import { usePageMeta } from '../hooks/usePageMeta';
import { getPlace, listCuisines, listNearbyRestaurants } from '../services/geoService';
import { formatMoney } from '../utils/format';
import { friendlyDbError } from '../utils/errors';

const RADII = [1, 2, 3, 5, 10, 15, 20];
const SORTS = [['distance', 'Nearest'], ['eta', 'Fastest delivery'], ['rating', 'Top rated']];
const PRICES = [[0, 'Any price'], [1, '₦'], [2, '₦₦ or less'], [3, '₦₦₦ or less']];
const RATINGS = [[0, 'Any rating'], [3, '3+ stars'], [4, '4+ stars'], [4.5, '4.5+ stars']];
const ETAS = [[0, 'Any time'], [20, 'Under 20 min'], [30, 'Under 30 min'], [45, 'Under 45 min'], [60, 'Under 60 min']];
const naira = (n) => '₦'.repeat(n);

// Where the customer is. Kept only in this browser tab (sessionStorage); the server just computes distances and forgets it.
function loadSaved() {
  try { const v = JSON.parse(sessionStorage.getItem('nearby-location') || 'null'); return v && Number.isFinite(v.lat) && Number.isFinite(v.lng) ? v : null; }
  catch { return null; }
}
function save(loc) { try { sessionStorage.setItem('nearby-location', JSON.stringify(loc)); } catch { /* private mode: fine */ } }

export default function NearbyPage() {
  usePageMeta({ title: 'Restaurants near you', description: 'Find restaurants near you, with distance, rating and delivery time, and order online.' });
  const [loc, setLoc] = useState(loadSaved);                       // { lat, lng, label }
  const [locStatus, setLocStatus] = useState('idle');              // idle | locating | denied | unavailable | resolving
  const [locError, setLocError] = useState('');
  const [filters, setFilters] = useState({ radius: 5, cuisine: '', price: 0, rating: 0, eta: 0, sort: 'distance' });
  const [cuisines, setCuisines] = useState([]);
  const [state, setState] = useState({ items: [], loading: false, error: null });
  const [attempt, setAttempt] = useState(0);
  const askedAuto = useRef(false);

  const set = (k) => (e) => setFilters((f) => ({ ...f, [k]: e.target.value }));

  const locateMe = useCallback(() => {
    if (!('geolocation' in navigator)) { setLocStatus('unavailable'); setLocError('Your browser cannot share its location. Search for your address instead.'); return; }
    setLocStatus('locating'); setLocError('');
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        const next = { lat: pos.coords.latitude, lng: pos.coords.longitude, label: 'Your current location' };
        setLoc(next); save(next); setLocStatus('idle');
      },
      (err) => {
        setLocStatus(err.code === 1 ? 'denied' : 'unavailable');
        setLocError(err.code === 1
          ? 'Location permission is off. You can search for your address instead.'
          : 'We could not find your location. Search for your address instead.');
      },
      { enableHighAccuracy: false, timeout: 10000, maximumAge: 5 * 60 * 1000 },
    );
  }, []);

  // If the browser already has permission, use it straight away; otherwise wait for the customer to choose.
  useEffect(() => {
    if (loc || askedAuto.current) return;
    askedAuto.current = true;
    navigator.permissions?.query({ name: 'geolocation' }).then((p) => { if (p.state === 'granted') locateMe(); }).catch(() => {});
  }, [loc, locateMe]);

  async function onPickAddress({ place_id, session }) {
    setLocStatus('resolving'); setLocError('');
    try {
      const p = await getPlace(place_id, session);
      const next = { lat: p.lat, lng: p.lng, label: p.label };
      setLoc(next); save(next); setLocStatus('idle');
    } catch (e) {
      setLocStatus('idle'); setLocError(e.message || 'Could not use that address. Please try another.');
    }
  }

  useEffect(() => { listCuisines().then(setCuisines).catch(() => setCuisines([])); }, []);

  useEffect(() => {
    if (!loc) return undefined;
    let cancelled = false;
    setState((s) => ({ ...s, loading: true, error: null }));
    listNearbyRestaurants({
      lat: loc.lat, lng: loc.lng, radiusKm: Number(filters.radius), cuisine: filters.cuisine,
      maxPrice: Number(filters.price), minRating: Number(filters.rating), maxEta: Number(filters.eta), sort: filters.sort,
    })
      .then((items) => { if (!cancelled) setState({ items, loading: false, error: null }); })
      .catch((e) => { console.error(e); if (!cancelled) setState({ items: [], loading: false, error: friendlyDbError(e) }); });
    return () => { cancelled = true; };
  }, [loc, filters, attempt]);

  const anyFilter = useMemo(() => filters.cuisine || Number(filters.price) || Number(filters.rating) || Number(filters.eta), [filters]);
  const bigger = RADII.find((r) => r > Number(filters.radius));

  // ---- step 1: where are you? ----
  if (!loc) {
    return (
      <section>
        <h1>Food near you</h1>
        <div className="order-card nearby-where">
          <p>Tell us where to deliver and we will show the restaurants that can reach you.</p>
          <button type="button" className="btn" onClick={locateMe} disabled={locStatus === 'locating' || locStatus === 'resolving'}>
            {locStatus === 'locating' ? 'Finding you…' : 'Use my current location'}
          </button>
          {locError && <p className="field-error" role="alert">{locError}</p>}
          <p className="muted small">or</p>
          <AddressSearch onSelect={onPickAddress} label="Search for your address" disabled={locStatus === 'resolving'} />
          {locStatus === 'resolving' && <Loading label="Setting your location…" />}
          <p className="muted small">We use your location only to measure distance. It is not saved on our servers.</p>
        </div>
      </section>
    );
  }

  // ---- step 2: the list ----
  return (
    <section>
      <h1>Food near you</h1>
      <p className="nearby-loc">
        <span aria-hidden="true">📍</span> {loc.label}{' '}
        <button type="button" className="btn btn-small btn-ghost" onClick={() => { setLoc(null); try { sessionStorage.removeItem('nearby-location'); } catch { /* ignore */ } }}>Change</button>
      </p>

      <div className="nearby-filters" role="group" aria-label="Filters and sorting">
        <label>Distance
          <select value={filters.radius} onChange={set('radius')}>{RADII.map((r) => <option key={r} value={r}>Within {r} km</option>)}</select>
        </label>
        <label>Cuisine
          <select value={filters.cuisine} onChange={set('cuisine')}>
            <option value="">All cuisines</option>
            {cuisines.map((c) => <option key={c} value={c}>{c.charAt(0).toUpperCase() + c.slice(1)}</option>)}
          </select>
        </label>
        <label>Price
          <select value={filters.price} onChange={set('price')}>{PRICES.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
        </label>
        <label>Rating
          <select value={filters.rating} onChange={set('rating')}>{RATINGS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
        </label>
        <label>Delivery time
          <select value={filters.eta} onChange={set('eta')}>{ETAS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
        </label>
        <label>Sort by
          <select value={filters.sort} onChange={set('sort')}>{SORTS.map(([v, l]) => <option key={v} value={v}>{l}</option>)}</select>
        </label>
      </div>

      {state.loading && state.items.length === 0 ? (
        <Loading label="Finding restaurants near you…" />
      ) : state.error ? (
        <ErrorMessage message={state.error} onRetry={() => setAttempt((n) => n + 1)} />
      ) : state.items.length === 0 ? (
        <EmptyState title="No restaurants found here">
          {anyFilter ? 'Try removing a filter. ' : ''}
          {bigger ? <button type="button" className="btn btn-small" onClick={() => setFilters((f) => ({ ...f, radius: bigger }))}>Search within {bigger} km</button> : 'Try a different address.'}
        </EmptyState>
      ) : (
        <>
          <p className="muted small" aria-live="polite">{state.items.length} restaurant{state.items.length === 1 ? '' : 's'} found</p>
          <div className="grid" aria-busy={state.loading}>
            {state.items.map((r) => (
              <Link key={r.id} to={`/r/${r.slug}`} className={`card restaurant-card ${r.is_open ? '' : 'restaurant-closed'}`}>
                <div className="nearby-photos" aria-hidden="true">
                  {(r.photos.length ? r.photos : r.logo_url ? [r.logo_url] : []).slice(0, 3).map((src) => <img key={src} src={src} alt="" loading="lazy" />)}
                  {!r.photos.length && !r.logo_url && <div className="card-img-placeholder nearby-ph">🍲</div>}
                </div>
                <div className="card-body">
                  <h3>{r.name}</h3>
                  <p className="small">
                    <span className={r.is_open ? 'tag tag-open' : 'tag tag-closed'}>{r.is_open ? 'Open' : 'Closed'}</span>{' '}
                    <strong>{r.distance_km} km</strong> · <strong>{r.eta_min}–{r.eta_max} min</strong> · <span title="Price level">{naira(r.price_level)}</span>
                  </p>
                  {r.rating_count > 0 ? (
                    <p className="rating-line">
                      <Stars value={r.rating_avg} label={`${r.rating_avg} out of 5 stars from ${r.rating_count} reviews`} />
                      <strong>{r.rating_avg.toFixed(1)}</strong> <span className="muted">({r.rating_count})</span>
                    </p>
                  ) : <p className="muted small">No reviews yet</p>}
                  {r.cuisines.length > 0 && <p className="chips">{r.cuisines.map((c) => <span key={c} className="chip">{c}</span>)}</p>}
                  {r.categories.length > 0 && <p className="muted small">{r.categories.join(' · ')}</p>}
                  <p className="muted small">Delivery from {formatMoney(r.base_delivery_fee)} · estimate, not a promise</p>
                </div>
              </Link>
            ))}
          </div>
        </>
      )}
    </section>
  );
}
