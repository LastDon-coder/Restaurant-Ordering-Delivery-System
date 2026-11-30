import { Suspense, lazy, useCallback, useEffect, useState } from 'react';
import { Link, useOutletContext } from 'react-router-dom';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import LiveBadge from '../components/LiveBadge';
import OrderStatusTrack from '../components/OrderStatusTrack';
import { ACTIVE, assignRider, listRiders, listStaffOrders, setOrderStatus } from '../services/orderService';
import DispatchChip from '../components/DispatchChip';
import { useRealtimeRefresh } from '../hooks/useRealtimeRefresh';
import { getDispatchBoard } from '../services/dispatchService';
import { requestRefund } from '../services/refundRequestService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';
import { CAN_ASSIGN, STAFF_ACTIONS, one, statusLabel } from '../utils/orders';

const TrackingMap = lazy(() => import('../components/TrackingMap'));

const FILTERS = [
  { key: 'active', label: 'Active', statuses: ACTIVE },
  { key: 'pending', label: 'Pending', statuses: ['pending'] },
  { key: 'confirmed', label: 'Confirmed', statuses: ['confirmed'] },
  { key: 'preparing', label: 'Preparing', statuses: ['preparing'] },
  { key: 'ready', label: 'Ready', statuses: ['ready_for_delivery'] },
  { key: 'out', label: 'Out for delivery', statuses: ['out_for_delivery'] },
  { key: 'done', label: 'Delivered', statuses: ['delivered'] },
  { key: 'closed', label: 'Closed', statuses: ['cancelled', 'rejected', 'failed'] },
  { key: 'all', label: 'All', statuses: null },
];

function OrderRow({ order, riders, dispatch, showRestaurant, canRequestRefund, onChanged }) {
  const pay = one(order.payments);
  const delivery = one(order.deliveries);
  const customer = one(order.profiles);
  const actions = STAFF_ACTIONS[order.order_status] ?? [];
  const unpaidOnline = pay?.payment_method === 'online' && pay?.payment_status !== 'paid';

  const canAskRefund = canRequestRefund && pay?.payment_method === 'online' && pay?.payment_status === 'paid';
  const onTheWay = order.order_status === 'out_for_delivery' && delivery?.delivery_status === 'picked_up';
  const [tracking, setTracking] = useState(false);
  const [askingRefund, setAskingRefund] = useState(false);
  const [refundReason, setRefundReason] = useState('');
  const [reasonFor, setReasonFor] = useState(null); // the action awaiting a reason
  const [reason, setReason] = useState('');
  const [riderId, setRiderId] = useState(delivery?.rider_id ?? '');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');

  async function run(fn) {
    setBusy(true);
    setError('');
    try {
      await fn();
      setReasonFor(null);
      setReason('');
      await onChanged();
    } catch (e) {
      console.error(e);
      setError(friendlyDbError(e));
    } finally {
      setBusy(false);
    }
  }

  const riderName = (id) => {
    const r = riders.find((x) => x.id === id);
    return r ? `${r.first_name} ${r.last_name}` : (dispatch?.rider_first_name ?? 'assigned rider');   // restaurants only ever learn a first name
  };

  return (
    <li className="order-card">
      <div className="order-head">
        <strong>Order #{order.id}</strong>
        <span className="muted small">{new Date(order.created_at).toLocaleString()}</span>
      </div>
      {showRestaurant && one(order.restaurants) && <p className="small">Restaurant: <strong>{one(order.restaurants).name}</strong></p>}
      <OrderStatusTrack status={order.order_status} />
      <p className="small">
        {customer ? `${customer.first_name} ${customer.last_name}` : 'Customer'}
        {customer?.phone && <> · <a href={`tel:${customer.phone}`}>{customer.phone}</a></>}
      </p>
      <p className="muted small">{order.order_items.map((i) => `${i.quantity}× ${i.food_name}`).join(', ')}</p>
      <p className="muted small">
        {order.delivery_street_address}, {order.delivery_city}, {order.delivery_state}
        {order.delivery_landmark ? ` (${order.delivery_landmark})` : ''}
      </p>
      <p className="small">Area: <strong>{order.delivery_zone_name ?? 'Other area'}</strong> · Delivery fee {formatMoney(order.delivery_fee)}</p>
      <p>
        <strong>{formatMoney(order.total_amount)}</strong>
        {pay && (
          <span className={`pill ${pay.payment_status === 'paid' ? 'pill-ok' : 'pill-wait'}`}>
            {statusLabel(pay.payment_method)} · {statusLabel(pay.payment_status)}
          </span>
        )}
      </p>

      {actions.length > 0 && (
        <div className="inline-actions">
          {actions.map((a) => {
            const blocked = a.to === 'confirmed' && unpaidOnline;
            return (
              <button
                key={a.to}
                type="button"
                className={`btn btn-small ${a.reason ? 'btn-ghost' : ''}`}
                disabled={busy || blocked}
                title={blocked ? 'Waiting for the online payment' : undefined}
                onClick={() => (a.reason ? setReasonFor(a) : run(() => setOrderStatus(order.id, a.to)))}
              >
                {a.label}
              </button>
            );
          })}
          {unpaidOnline && order.order_status === 'pending' && <span className="muted small">Awaiting online payment</span>}
        </div>
      )}

      {reasonFor && (
        <form
          className="inline-actions"
          onSubmit={(e) => {
            e.preventDefault();
            if (reason.trim()) run(() => setOrderStatus(order.id, reasonFor.to, reason.trim()));
          }}
        >
          <input
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder={`Reason to ${reasonFor.label.toLowerCase()} (required)`}
            maxLength={255}
            aria-label="Reason"
            autoFocus
          />
          <button className="btn btn-small btn-danger" type="submit" disabled={busy || !reason.trim()}>Confirm {reasonFor.label.toLowerCase()}</button>
          <button className="btn btn-small btn-ghost" type="button" onClick={() => setReasonFor(null)} disabled={busy}>Back</button>
        </form>
      )}

      {CAN_ASSIGN.includes(order.order_status) && dispatch && (
        <div className="inline-actions">
          <DispatchChip state={dispatch.dispatch_state} />
          {dispatch.rider_first_name && (
            <span className="small">Rider: <strong>{dispatch.rider_first_name}</strong>
              {dispatch.rider_phone && <> · <a href={`tel:${dispatch.rider_phone}`}>{dispatch.rider_phone}</a></>}</span>
          )}
          {dispatch.dispatch_state === 'pending' && <Link className="btn btn-small" to="/restaurant/dispatch">Find a rider</Link>}
          {dispatch.dispatch_state === 'assigned' && <Link className="btn btn-small btn-ghost" to="/restaurant/dispatch">Open dispatch</Link>}
        </div>
      )}
      {CAN_ASSIGN.includes(order.order_status) && !dispatch && riders.length > 0 && (
        <form
          className="inline-actions"
          onSubmit={(e) => {
            e.preventDefault();
            if (riderId) run(() => assignRider(order.id, riderId));
          }}
        >
          {delivery && <span className="small">Rider: <strong>{riderName(delivery.rider_id)}</strong></span>}
          <select value={riderId} onChange={(e) => setRiderId(e.target.value)} aria-label="Choose rider">
            <option value="">{delivery ? 'Change rider…' : 'Choose a rider…'}</option>
            {riders.map((r) => <option key={r.id} value={r.id}>{r.first_name} {r.last_name}</option>)}
          </select>
          <button className="btn btn-small" type="submit" disabled={busy || !riderId || riderId === delivery?.rider_id}>
            {delivery ? 'Reassign' : 'Assign rider'}
          </button>
        </form>
      )}
      {!CAN_ASSIGN.includes(order.order_status) && delivery && (
        <p className="small">Rider: <strong>{riderName(delivery.rider_id)}</strong> ({statusLabel(delivery.delivery_status)})</p>
      )}
      {onTheWay && (
        <div className="inline-actions"><button type="button" className="btn btn-small btn-ghost" onClick={() => setTracking((t) => !t)}>{tracking ? 'Hide map' : 'Track rider'}</button></div>
      )}
      {onTheWay && tracking && <Suspense fallback={<Loading label="Loading map…" />}><TrackingMap orderId={order.id} /></Suspense>}
      {canAskRefund && !askingRefund && (
        <div className="inline-actions"><button type="button" className="btn btn-small btn-ghost" onClick={() => setAskingRefund(true)}>Request refund</button></div>
      )}
      {askingRefund && (
        <form className="inline-actions" onSubmit={(e) => { e.preventDefault(); if (refundReason.trim()) run(async () => { await requestRefund(order.id, refundReason.trim()); setAskingRefund(false); setRefundReason(''); }); }}>
          <input value={refundReason} onChange={(e) => setRefundReason(e.target.value)} placeholder="Why should this be refunded? (sent to the platform admin)" maxLength={255} aria-label="Refund request reason" autoFocus />
          <button className="btn btn-small" type="submit" disabled={busy || !refundReason.trim()}>Send request</button>
          <button className="btn btn-small btn-ghost" type="button" onClick={() => setAskingRefund(false)} disabled={busy}>Back</button>
        </form>
      )}
      {error && <p className="field-error" role="alert">{error}</p>}
    </li>
  );
}

export default function StaffOrdersPage() {
  const ctx = useOutletContext();                    // inside the restaurant dashboard: that restaurant; for the admin: undefined = all
  const restaurantId = ctx?.restaurant?.id ?? null;
  const [filterKey, setFilterKey] = useState('active');
  const [orders, setOrders] = useState([]);
  const [riders, setRiders] = useState([]);
  const [board, setBoard] = useState({});                // order id -> dispatch info (restaurant view)
  const [state, setState] = useState('loading');
  const [error, setError] = useState('');

  const load = useCallback(async (quiet = false) => {
    if (!quiet) setState('loading');
    try {
      const statuses = FILTERS.find((f) => f.key === filterKey).statuses;
      // A restaurant's team never reads the rider list (that would expose their contact details): they see dispatch info
      // (first name, stage) and use the Dispatch tab. Only the platform admin's all-restaurants view keeps the direct picker.
      const [o, r, b] = await Promise.all([
        listStaffOrders(statuses, restaurantId),
        restaurantId ? Promise.resolve([]) : listRiders(),
        restaurantId ? getDispatchBoard(restaurantId) : Promise.resolve([]),
      ]);
      setOrders(o);
      setRiders(r);
      setBoard(Object.fromEntries(b.map((x) => [x.order_id, x])));
      setState('ready');
    } catch (e) {
      console.error(e);
      setError(friendlyDbError(e));
      setState('error');
    }
  }, [filterKey, restaurantId]);

  useEffect(() => { load(); }, [load]);
  // New orders and status changes appear instantly. RLS limits events to this restaurant's orders (the admin gets all);
  // the filter just narrows it further. Deliveries are watched too so an assigned rider shows up without a reload.
  const live = useRealtimeRefresh(
    [{ table: 'orders', ...(restaurantId ? { filter: `restaurant_id=eq.${restaurantId}` } : {}) }, { table: 'deliveries' }],
    load,
  );

  return (
    <section>
      <div className="order-head">
        <h1>Orders</h1>
        <span className="inline-actions"><LiveBadge status={live} /><button type="button" className="btn btn-ghost btn-small" onClick={() => load()}>Refresh</button></span>
      </div>
      <div className="tabs" role="tablist" aria-label="Order filter">
        {FILTERS.map((f) => (
          <button key={f.key} type="button" role="tab" aria-selected={f.key === filterKey} className={`tab ${f.key === filterKey ? 'tab-on' : ''}`} onClick={() => setFilterKey(f.key)}>
            {f.label}
          </button>
        ))}
      </div>
      {state === 'loading' && <Loading label="Loading orders…" />}
      {state === 'error' && <ErrorMessage message={error} onRetry={load} />}
      {state === 'ready' && orders.length === 0 && <EmptyState title="No orders here" />}
      {state === 'ready' && orders.length > 0 && (
        <ul className="cart-list">
          {orders.map((o) => <OrderRow key={`${o.id}-${o.order_status}`} order={o} riders={riders} dispatch={board[o.id]} showRestaurant={!restaurantId} canRequestRefund={Boolean(ctx?.canManage)} onChanged={() => load(true)} />)}
        </ul>
      )}
    </section>
  );
}
