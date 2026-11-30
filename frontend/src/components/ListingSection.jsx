import { useCallback, useEffect, useState } from 'react';
import AddressSearch from './AddressSearch';
import { ErrorMessage, Loading } from './StateMessage';
import { getRestaurantListing, saveRestaurantPin, updateRestaurantListing } from '../services/geoService';
import { friendlyDbError } from '../utils/errors';

// Owner/manager: where the restaurant is (so it shows on the "Near me" page and riders can be ranked) and how it is listed.
export default function ListingSection({ restaurantId }) {
  const [state, setState] = useState({ data: null, loading: true, error: null });
  const [cuisines, setCuisines] = useState('');
  const [price, setPrice] = useState(2);
  const [prep, setPrep] = useState(20);
  const [pinBusy, setPinBusy] = useState(false);
  const [pinMsg, setPinMsg] = useState({ ok: '', error: '' });
  const [busy, setBusy] = useState(false);
  const [msg, setMsg] = useState({ ok: '', error: '' });

  const load = useCallback(async () => {
    setState((s) => ({ ...s, loading: true, error: null }));
    try {
      const data = await getRestaurantListing(restaurantId);
      setState({ data, loading: false, error: null });
      setCuisines((data.cuisines ?? []).join(', ')); setPrice(data.price_level); setPrep(data.prep_minutes);
    } catch (e) { console.error(e); setState({ data: null, loading: false, error: friendlyDbError(e) }); }
  }, [restaurantId]);
  useEffect(() => { setMsg({ ok: '', error: '' }); setPinMsg({ ok: '', error: '' }); load(); }, [load]);

  async function onPick({ place_id, session }) {
    setPinBusy(true); setPinMsg({ ok: '', error: '' });
    try {
      const saved = await saveRestaurantPin(restaurantId, place_id, session);   // the server geocodes and saves
      setPinMsg({ ok: `Pinned: ${saved.label}`, error: '' });
      await load();
    } catch (e) { console.error(e); setPinMsg({ ok: '', error: e.message || 'Could not save the location.' }); }
    finally { setPinBusy(false); }
  }

  const tags = cuisines.split(',').map((c) => c.trim()).filter(Boolean);
  const prepNum = Number(prep);
  const valid = tags.length <= 5 && tags.every((c) => c.length >= 2 && c.length <= 30) && Number.isInteger(prepNum) && prepNum >= 5 && prepNum <= 180;

  async function submit(e) {
    e.preventDefault();
    setBusy(true); setMsg({ ok: '', error: '' });
    try {
      await updateRestaurantListing(restaurantId, { cuisines: tags, priceLevel: Number(price), prepMinutes: prepNum });
      setMsg({ ok: 'Listing saved.', error: '' }); await load();
    } catch (err) { console.error(err); setMsg({ ok: '', error: friendlyDbError(err) }); }
    finally { setBusy(false); }
  }

  if (state.loading && !state.data) return <Loading label="Loading location…" />;
  if (state.error) return <ErrorMessage message={state.error} onRetry={load} />;
  const d = state.data;

  return (
    <>
      <div className="form">
        <h2>Location on the map</h2>
        {d.lat != null ? (
          <p>📍 <strong>{d.location_label || 'Pinned'}</strong></p>
        ) : (
          <p className="form-error">No location yet. Customers cannot find you on the Near me page and riders cannot be ranked until you set one.</p>
        )}
        <AddressSearch label={d.lat != null ? 'Move the pin: search your address' : 'Search your restaurant address'} onSelect={onPick} disabled={pinBusy} />
        {pinBusy && <p className="muted small" role="status">Saving location…</p>}
        {pinMsg.ok && <p role="status" className="small">{pinMsg.ok}</p>}
        {pinMsg.error && <p className="form-error" role="alert">{pinMsg.error}</p>}
        <p className="muted small">Pick one of the suggestions. Our server looks up the exact spot, so it cannot be typed in by hand.</p>
      </div>

      <form className="form" noValidate onSubmit={submit}>
        <h2>How you are listed</h2>
        <label>Cuisines (up to 5, separated by commas)
          <input value={cuisines} onChange={(e) => setCuisines(e.target.value)} placeholder="e.g. Nigerian, Grills, Pizza" maxLength={150} />
        </label>
        <label>Price level
          <select value={price} onChange={(e) => setPrice(e.target.value)}>
            <option value={1}>₦ — budget</option><option value={2}>₦₦ — moderate</option>
            <option value={3}>₦₦₦ — pricey</option><option value={4}>₦₦₦₦ — premium</option>
          </select>
        </label>
        <label>Kitchen preparation time (minutes)
          <input type="number" inputMode="numeric" min="5" max="180" step="1" value={prep} onChange={(e) => setPrep(e.target.value)} aria-invalid={!valid} />
        </label>
        <p className="muted small">Customers see the delivery time as your preparation time plus travel, as an estimate.</p>
        <button className="btn" type="submit" disabled={busy || !valid}>Save listing</button>
        {msg.ok && <p role="status" className="small">{msg.ok}</p>}
        {msg.error && <p className="form-error" role="alert">{msg.error}</p>}
      </form>
    </>
  );
}
