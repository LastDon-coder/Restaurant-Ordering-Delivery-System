import { useCallback, useEffect, useState } from 'react';
import { Link, useOutletContext } from 'react-router-dom';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { getRestaurantDashboard } from '../services/restaurantDashboardService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';
import { statusLabel } from '../utils/orders';

const lagosDay = (offsetDays = 0) =>
  new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Lagos' }).format(new Date(Date.now() + offsetDays * 86400000));
const RANGES = [{ days: 7, label: 'Last 7 days' }, { days: 30, label: 'Last 30 days' }, { days: 90, label: 'Last 90 days' }];
const n = (v) => Number(v ?? 0).toLocaleString('en-NG');

// Donut groups. Colours differ in lightness, not just hue; every slice is also named in the legend.
const GROUPS = [
  { key: 'delivered', label: 'Delivered', color: '#c2410c', statuses: ['delivered'] },
  { key: 'kitchen', label: 'In progress', color: '#f4a261', statuses: ['pending', 'confirmed', 'preparing', 'ready_for_delivery'] },
  { key: 'out', label: 'Out for delivery', color: '#1f1a17', statuses: ['out_for_delivery'] },
  { key: 'closed', label: 'Cancelled or rejected', color: '#b8afa6', statuses: ['cancelled', 'rejected', 'failed'] },
];
const R = 70;
const C = 2 * Math.PI * R;

function trend(now, prev) {
  now = Number(now); prev = Number(prev);
  if (!prev) return now ? 'No earlier period to compare' : 'Nothing yet this period';
  const pct = ((now - prev) / prev) * 100;
  return `${pct >= 0 ? '+' : ''}${pct.toFixed(1)}% vs previous period`;
}
function ago(iso) {
  const mins = Math.max(0, Math.round((Date.now() - new Date(iso).getTime()) / 60000));
  if (mins < 1) return 'Just now';
  if (mins < 60) return `${mins} min ago`;
  if (mins < 1440) return `${Math.round(mins / 60)} h ago`;
  return `${Math.round(mins / 1440)} d ago`;
}
const pillClass = (s) => (s === 'delivered' ? 'pill-ok' : ['cancelled', 'rejected', 'failed'].includes(s) ? 'pill-cancelled' : 'pill-wait');

function Stat({ label, value, note }) {
  return (
    <div className="dash-stat">
      <span className="dash-label">{label}</span>
      <strong className="dash-value">{value}</strong>
      <span className="dash-note">{note}</span>
    </div>
  );
}

function Donut({ by, total }) {
  const groups = GROUPS.map((g) => ({ ...g, count: g.statuses.reduce((s, k) => s + Number(by[k] ?? 0), 0) }));
  let offset = 0;
  const label = groups.map((g) => `${total ? ((g.count / total) * 100).toFixed(1) : 0}% ${g.label}`).join(', ');
  return (
    <div className="dash-donut-wrap">
      <div className="dash-donut">
        <svg role="img" aria-label={`Order status: ${label}`} width="180" height="180" viewBox="0 0 180 180" fill="none" strokeWidth="22">
          <circle cx="90" cy="90" r={R} stroke="#eadfd3" />
          <g transform="rotate(-90 90 90)">
            {total > 0 && groups.map((g) => {
              const len = (g.count / total) * C;
              const el = g.count > 0 && <circle key={g.key} cx="90" cy="90" r={R} stroke={g.color} strokeDasharray={`${len} ${C}`} strokeDashoffset={-offset} />;
              offset += len;
              return el;
            })}
          </g>
        </svg>
        <div className="dash-donut-center"><strong>{n(total)}</strong><span>Total orders</span></div>
      </div>
      <ul className="dash-legend">
        {groups.map((g) => (
          <li key={g.key}>
            <span className="dash-swatch" style={{ background: g.color }} aria-hidden="true" />
            <span className="dash-grow">{g.label}</span>
            <strong>{total ? ((g.count / total) * 100).toFixed(1) : '0.0'}%</strong>
          </li>
        ))}
      </ul>
    </div>
  );
}

export default function RestaurantDashboardPage() {
  const { restaurant: r } = useOutletContext();
  const [days, setDays] = useState(30);
  const [d, setD] = useState(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      setD(await getRestaurantDashboard(r.id, lagosDay(-(days - 1)), lagosDay()));
    } catch (e) {
      console.error(e);
      setError(friendlyDbError(e));
    } finally {
      setLoading(false);
    }
  }, [r.id, days]);
  useEffect(() => { setD(null); load(); }, [load]);

  const money = d?.can_see_money;
  const logo = r.logo_url;

  return (
    <>
      <div className="dash-head">
        <div className="dash-rest">
          {logo ? <img src={logo} alt="" className="dash-logo" /> : <span className="dash-logo dash-logo-empty" aria-hidden="true">{r.name.slice(0, 1)}</span>}
          <div>
            <h1>{r.name} <span className={`dash-open ${r.is_open ? 'is-open' : ''}`}>{r.is_open ? 'Open' : 'Closed'}</span></h1>
            {r.address && <p className="muted">{r.address}</p>}
          </div>
        </div>
        <label className="dash-range">
          <span className="sr-only">Period</span>
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            {RANGES.map((x) => <option key={x.days} value={x.days}>{x.label}</option>)}
          </select>
        </label>
      </div>

      {loading && !d && <Loading label="Loading dashboard…" />}
      {error && <ErrorMessage message={error} onRetry={load} />}
      {d && (
        <>
          <section className="dash-grid" aria-label="Key numbers">
            <Stat label="Total orders" value={n(d.orders)} note={trend(d.orders, d.orders_prev)} />
            {money && <Stat label="Total revenue" value={formatMoney(d.revenue)} note={trend(d.revenue, d.revenue_prev)} />}
            <Stat label="Average order value" value={formatMoney(d.avg_order_value)} note="Delivered orders only" />
            <Stat label="Average rating" value={d.rating_avg == null ? 'No ratings yet' : `${d.rating_avg} out of 5`} note={`From ${n(d.rating_count)} approved review${Number(d.rating_count) === 1 ? '' : 's'}`} />
          </section>

          <section className="dash-cols">
            <div className="dash-panel dash-wide">
              <div className="dash-panel-head"><h2>Recent orders</h2><Link to="/restaurant/orders">View all</Link></div>
              {d.recent_orders.length === 0 ? <EmptyState title="No orders yet" /> : (
                <div className="dash-scroll">
                  <table className="dash-table">
                    <thead><tr><th>Order</th><th>Items</th><th>Amount</th><th>Status</th><th>Time</th></tr></thead>
                    <tbody>
                      {d.recent_orders.map((o) => (
                        <tr key={o.id}>
                          <td><strong>#{o.id}</strong></td>
                          <td>{n(o.items)} item{Number(o.items) === 1 ? '' : 's'}</td>
                          <td>{formatMoney(o.total)}</td>
                          <td><span className={`pill ${pillClass(o.status)}`} style={{ marginLeft: 0 }}>{statusLabel(o.status)}</span></td>
                          <td className="muted">{ago(o.at)}</td>
                        </tr>
                      ))}
                    </tbody>
                  </table>
                </div>
              )}
            </div>
            <div className="dash-panel">
              <div className="dash-panel-head"><h2>Order status</h2><Link to="/restaurant/orders">View orders</Link></div>
              {Number(d.orders) === 0 ? <EmptyState title="No orders in this period" /> : <Donut by={d.by_status} total={Number(d.orders)} />}
              <p className="muted small">{n(d.open_orders)} order{Number(d.open_orders) === 1 ? '' : 's'} open right now.</p>
            </div>
          </section>

          <section className="dash-cols">
            <div className="dash-panel dash-wide">
              <div className="dash-panel-head"><h2>Top menu items</h2>{r && <Link to="/restaurant/reviews">Reviews</Link>}</div>
              {d.top_items.length === 0 ? <EmptyState title="No delivered orders in this period" /> : (
                <ol className="dash-list">
                  {d.top_items.map((it, i) => (
                    <li key={it.name}>
                      <span className="dash-rank">{i + 1}</span>
                      {it.image_url ? <img className="dash-thumb" src={it.image_url} alt="" loading="lazy" /> : <span className="dash-thumb dash-thumb-empty" aria-hidden="true" />}
                      <span className="dash-grow"><strong>{it.name}</strong><small>{n(it.quantity)} sold</small></span>
                      {money && <strong>{formatMoney(it.revenue)}</strong>}
                    </li>
                  ))}
                </ol>
              )}
            </div>
            {money && (
              <div className="dash-panel dash-dark-panel">
                <div className="dash-panel-head"><h2>Balance and payouts</h2><Link to="/restaurant/sales">Sales</Link></div>
                <span className="dash-label">{Number(d.balance.outstanding) >= 0 ? 'Vmart owes you' : 'You owe Vmart'}</span>
                <strong className="dash-value">{formatMoney(Math.abs(d.balance.outstanding))}</strong>
                <div className="dash-rule" />
                <div className="dash-kv"><span>Last payout</span><strong>{d.last_payout ? formatMoney(d.last_payout.amount) : 'None yet'}</strong></div>
                {d.last_payout && <div className="dash-kv"><span>Paid on</span><strong>{new Date(d.last_payout.at).toLocaleDateString('en-NG', { day: 'numeric', month: 'short', year: 'numeric' })}</strong></div>}
                <div className="dash-kv"><span>Vmart commission</span><strong>{Number(r.commission_percent ?? 10)}% food, {Number(r.delivery_commission_percent ?? 10)}% delivery</strong></div>
              </div>
            )}
          </section>
        </>
      )}
    </>
  );
}
