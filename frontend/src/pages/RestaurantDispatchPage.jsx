import { Suspense, lazy, useCallback, useEffect, useState } from 'react';
import { Link, useOutletContext } from 'react-router-dom';
import DispatchChip, { RiderStatusChip } from '../components/DispatchChip';
import LiveBadge from '../components/LiveBadge';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { useRealtimeRefresh } from '../hooks/useRealtimeRefresh';
import { dispatchCancel, dispatchOffer, getDispatchBoard, listNearbyRiders, rankRiders } from '../services/dispatchService';
import { getRestaurantListing } from '../services/geoService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';
import { statusLabel } from '../utils/orders';

const RidersMap = lazy(() => import('../components/RidersMap'));   // map code loads only on this page

function mmss(s) { return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`; }

function OrderCard({ order, stamp, onChanged }) {
  const [ranking, setRanking] = useState(null);          // { riders, google } after "Find riders"
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);

  const state = order.dispatch_state;
  const left = order.offer ? Math.max(0, order.offer.seconds_left - Math.floor((now - stamp) / 1000)) : 0;
  useEffect(() => { if (order.offer && left === 0) onChanged(true); }, [order.offer, left, onChanged]);     // the server cascades; fetch the result

  async function run(fn) {
    setBusy(true); setError('');
    try { await fn(); } catch (e) { console.error(e); setError(e.code ? friendlyDbError(e) : (e.message || 'Something went wrong.')); }
    finally { setBusy(false); }
  }
  const find = () => run(async () => { setRanking(await rankRiders(order.order_id)); });
  const offer = (riderId) => run(async () => { await dispatchOffer(order.order_id, riderId); setRanking(null); await onChanged(true); });
  const cancel = () => run(async () => { await dispatchCancel(order.order_id); setRanking(null); await onChanged(true); });

  return (
    <li className="order-card">
      <div className="order-head">
        <strong>Order #{order.order_id}</strong>
        <span className="muted small">{new Date(order.created_at).toLocaleTimeString()}</span>
      </div>
      <p className="small">
        Kitchen: <strong>{statusLabel(order.order_status)}</strong> · {order.items} item{order.items === 1 ? '' : 's'} · {formatMoney(order.total_amount)}
        {order.delivery_zone ? ` · ${order.delivery_zone}` : ''}
      </p>
      <p><DispatchChip state={state} /></p>

      {state === 'assigned' && order.offer && (
        <>
          <p>Waiting for <strong>{order.rider_first_name}</strong> to accept · <strong role="timer">{mmss(left)}</strong> left{order.offer.auto ? ' (offered automatically)' : ''}</p>
          <p className="muted small">If there is no answer, the next nearest available rider is asked automatically{order.queue_count > 0 ? ` (${order.queue_count} in line)` : ', but no one else is in line'}.</p>
          <div className="inline-actions"><button type="button" className="btn btn-small btn-ghost" disabled={busy} onClick={cancel}>Cancel request</button></div>
        </>
      )}
      {(state === 'accepted' || state === 'picked_up') && (
        <p className="small">Rider: <strong>{order.rider_first_name}</strong>
          {order.rider_phone && <> · <a href={`tel:${order.rider_phone}`}>{order.rider_phone}</a></>}</p>
      )}

      {state === 'pending' && (
        <>
          {order.last_outcome && (
            <p className="form-error" role="status">
              {order.last_outcome === 'declined' ? 'The last rider declined' : 'The last rider did not answer in 3 minutes'}, and no one else is in line. Find riders again to try more.
            </p>
          )}
          <div className="inline-actions">
            <button type="button" className="btn btn-small" disabled={busy} onClick={find}>{busy && !ranking ? 'Finding riders…' : ranking ? 'Refresh riders' : 'Find riders'}</button>
          </div>
        </>
      )}

      {ranking && state === 'pending' && (
        ranking.riders.length === 0 ? (
          <p className="muted small" role="status">No available riders nearby right now. Try again in a moment.</p>
        ) : (
          <>
            <p className="muted small">
              Closest first by {ranking.google ? 'real driving time (Google)' : 'estimated travel time (live traffic was unavailable)'}. Pick a rider; if they do not accept within 3 minutes the next one is asked.
            </p>
            <ol className="rank-list">
              {ranking.riders.map((r, i) => (
                <li key={r.rider_id} className="rank-row">
                  <span><strong>{r.first_name}</strong>{i === 0 && <span className="pill pill-ok">Best match</span>}<br />
                    <span className="muted small">~{r.eta_minutes} min away · {r.distance_km} km{r.source === 'estimate' ? ' · estimate' : ''}</span></span>
                  <button type="button" className={`btn btn-small ${i === 0 ? '' : 'btn-ghost'}`} disabled={busy} onClick={() => offer(r.rider_id)}>Ask {r.first_name}</button>
                </li>
              ))}
            </ol>
          </>
        )
      )}
      {error && <p className="field-error" role="alert">{error}</p>}
    </li>
  );
}

export default function RestaurantDispatchPage() {
  const { restaurant, live: restaurantLive } = useOutletContext();
  const id = restaurant.id;
  const [board, setBoard] = useState({ items: [], stamp: Date.now(), state: 'loading', error: '' });
  const [riders, setRiders] = useState({ items: [], state: 'loading', error: '', code: null });
  const [pin, setPin] = useState(undefined);              // undefined = loading, null = none, { lat, lng } = set

  const loadBoard = useCallback(async (quiet = false) => {
    if (!quiet) setBoard((b) => ({ ...b, state: 'loading' }));
    try { const items = await getDispatchBoard(id); setBoard({ items, stamp: Date.now(), state: 'ready', error: '' }); }
    catch (e) { console.error(e); setBoard((b) => ({ ...b, state: 'error', error: friendlyDbError(e) })); }
  }, [id]);

  const loadRiders = useCallback(async () => {
    try { const items = await listNearbyRiders(id, 10); setRiders({ items, state: 'ready', error: '', code: null }); }
    catch (e) { console.error(e); setRiders((r) => ({ ...r, state: 'error', error: friendlyDbError(e), code: e.code })); }
  }, [id]);

  useEffect(() => {
    setPin(undefined);
    getRestaurantListing(id).then((l) => setPin(l.lat == null ? null : { lat: l.lat, lng: l.lng })).catch(() => setPin(null));
  }, [id]);
  useEffect(() => { loadBoard(); }, [loadBoard]);
  useEffect(() => {                                    // rider positions: re-read every 10 s (positions never go through Realtime)
    if (pin === undefined || pin === null) return undefined;
    loadRiders();
    const t = setInterval(loadRiders, 10000);
    return () => clearInterval(t);
  }, [pin, loadRiders]);

  const liveStatus = useRealtimeRefresh(
    [{ table: 'delivery_offers', filter: `restaurant_id=eq.${id}` }, { table: 'orders', filter: `restaurant_id=eq.${id}` }, { table: 'deliveries' }],
    loadBoard, { liveEveryMs: 15000, offlineEveryMs: 5000 },
  );

  const mapRiders = riders.items.filter((r) => r.lat != null);

  return (
    <div>
      <div className="order-head">
        <h2>Dispatch</h2>
        <span className="inline-actions"><LiveBadge status={liveStatus} /><button type="button" className="btn btn-ghost btn-small" onClick={() => { loadBoard(); loadRiders(); }}>Refresh</button></span>
      </div>
      {!restaurantLive && <p className="muted">Dispatch is available once your restaurant is approved.</p>}
      {pin === null && (
        <p className="form-error" role="status">
          Your restaurant has no location yet, so riders cannot be ranked by distance. Set it under <Link to="/restaurant/settings">Settings → Location on the map</Link>.
        </p>
      )}

      <div className="dispatch-grid">
        <div>
          <h3>Orders needing a rider</h3>
          {board.state === 'loading' && <Loading label="Loading orders…" />}
          {board.state === 'error' && <ErrorMessage message={board.error} onRetry={() => loadBoard()} />}
          {board.state === 'ready' && board.items.length === 0 && <EmptyState title="Nothing to dispatch">Confirmed orders appear here so you can ask a rider to pick them up.</EmptyState>}
          {board.state === 'ready' && board.items.length > 0 && (
            <ul className="cart-list">
              {board.items.map((o) => <OrderCard key={o.order_id} order={o} stamp={board.stamp} onChanged={loadBoard} />)}
            </ul>
          )}
        </div>

        <aside>
          <h3>Riders near you</h3>
          {pin && (
            <Suspense fallback={<Loading label="Loading map…" />}>
              <RidersMap restaurant={{ lat: pin.lat, lng: pin.lng, name: restaurant.name }} riders={mapRiders} />
            </Suspense>
          )}
          {riders.state === 'loading' && pin && <Loading label="Looking for riders…" />}
          {riders.state === 'error' && pin && <ErrorMessage message={riders.error} onRetry={loadRiders} />}
          {riders.state === 'ready' && riders.items.length === 0 && <p className="muted" role="status">No riders are online within 10 km right now.</p>}
          {riders.state === 'ready' && riders.items.length > 0 && (
            <ul className="rider-list">
              {riders.items.map((r) => (
                <li key={r.rider_id} className="rank-row">
                  <span><strong>{r.first_name}</strong> <RiderStatusChip status={r.status} /><br />
                    <span className="muted small">{r.distance_km} km away · updated {r.seconds_since_update < 10 ? 'just now' : `${r.seconds_since_update}s ago`}</span></span>
                </li>
              ))}
            </ul>
          )}
          <p className="muted small">You see riders&apos; first names, status and current position only while they are online. No phone numbers or location history.</p>
        </aside>
      </div>
    </div>
  );
}
