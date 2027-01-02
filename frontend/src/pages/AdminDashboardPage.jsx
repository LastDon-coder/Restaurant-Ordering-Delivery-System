import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { useAuth } from '../context/AuthContext';
import { getAdminDashboard } from '../services/dashboardService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';

const lagosDay = (offsetDays = 0) =>
  new Intl.DateTimeFormat('en-CA', { timeZone: 'Africa/Lagos' }).format(new Date(Date.now() + offsetDays * 86400000));

const RANGES = [{ days: 7, label: 'Last 7 days' }, { days: 30, label: 'Last 30 days' }, { days: 90, label: 'Last 90 days' }];
const STATUSES = [
  ['delivered', 'Delivered'], ['pending', 'Pending'], ['confirmed', 'Confirmed'], ['preparing', 'Preparing'],
  ['ready_for_delivery', 'Ready for delivery'], ['out_for_delivery', 'Out for delivery'], ['cancelled', 'Cancelled'],
];
const n = (v) => Number(v ?? 0).toLocaleString('en-NG');

function trend(now, prev) {
  now = Number(now); prev = Number(prev);
  if (!prev) return now ? 'No earlier orders to compare' : 'Nothing yet this period';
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

function Stat({ label, value, note }) {
  return (
    <div className="dash-stat">
      <span className="dash-label">{label}</span>
      <strong className="dash-value">{value}</strong>
      <span className="dash-note">{note}</span>
    </div>
  );
}

export default function AdminDashboardPage() {
  const { profile } = useAuth();
  const [days, setDays] = useState(30);
  const [d, setD] = useState(null);
  const [error, setError] = useState('');
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    setError('');
    try {
      setD(await getAdminDashboard(lagosDay(-(days - 1)), lagosDay()));
    } catch (e) {
      console.error(e);
      setError(friendlyDbError(e));
    } finally {
      setLoading(false);
    }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  const hour = Number(new Intl.DateTimeFormat('en-GB', { timeZone: 'Africa/Lagos', hour: 'numeric', hour12: false }).format(new Date()));
  const greet = hour < 12 ? 'Good morning' : hour < 17 ? 'Good afternoon' : 'Good evening';
  const by = d?.by_status ?? {};
  const other = Number(by.rejected ?? 0) + Number(by.failed ?? 0);

  return (
    <>
      <div className="dash-head">
        <div>
          <h1>{greet}, {profile?.first_name ?? 'Admin'}</h1>
          <p className="muted">How Vmart is doing across all restaurants.</p>
        </div>
        <label className="dash-range">
          <span className="sr-only">Period</span>
          <select value={days} onChange={(e) => setDays(Number(e.target.value))}>
            {RANGES.map((r) => <option key={r.days} value={r.days}>{r.label}</option>)}
          </select>
        </label>
      </div>

      {loading && !d && <Loading label="Loading dashboard…" />}
      {error && <ErrorMessage message={error} onRetry={load} />}
      {d && (
        <>
          <section className="dash-grid" aria-label="Key numbers">
            <Stat label="Total orders" value={n(d.orders)} note={trend(d.orders, d.orders_prev)} />
            <Stat label="Total revenue" value={formatMoney(d.revenue)} note={trend(d.revenue, d.revenue_prev)} />
            <Stat label="Customers" value={n(d.customers)} note={`+${n(d.new_customers)} new this period`} />
            <Stat label="Restaurants" value={n(d.restaurants_active)} note={`${n(d.restaurants_open)} open now, ${n(d.restaurants_total)} in total`} />
          </section>

          <section className="dash-cols">
            <div className="dash-panel">
              <div className="dash-panel-head"><h2>Orders by status</h2><Link to="/staff/orders">View orders</Link></div>
              <div className="dash-status">
                {STATUSES.map(([k, label]) => <div key={k}><span>{label}</span><strong>{n(by[k])}</strong></div>)}
                <div><span>Rejected or failed</span><strong>{n(other)}</strong></div>
              </div>
            </div>

            <div className="dash-panel">
              <div className="dash-panel-head"><h2>Top restaurants</h2><Link to="/admin/reports">Money</Link></div>
              {d.top_restaurants.length === 0 ? <EmptyState title="No orders in this period" /> : (
                <ol className="dash-list">
                  {d.top_restaurants.map((r, i) => (
                    <li key={r.name}>
                      <span className="dash-rank">{i + 1}</span>
                      <span className="dash-grow"><strong>{r.name}</strong><small>{n(r.orders)} order{r.orders === 1 ? '' : 's'}</small></span>
                      <strong>{formatMoney(r.revenue)}</strong>
                    </li>
                  ))}
                </ol>
              )}
            </div>

            <div className="dash-panel">
              <div className="dash-panel-head"><h2>Recent activity</h2></div>
              {d.recent.length === 0 ? <EmptyState title="Nothing yet" /> : (
                <ul className="dash-list">
                  {d.recent.map((a, i) => (
                    <li key={i}>
                      <span className={`dash-dot dash-dot-${a.kind}`} aria-hidden="true" />
                      <span className="dash-grow">
                        <span>{a.text}{a.amount != null && `, ${formatMoney(a.amount)}`}</span>
                        <small>{ago(a.at)}</small>
                      </span>
                    </li>
                  ))}
                </ul>
              )}
            </div>
          </section>

          <section className="dash-grid dash-dark" aria-label="Quick stats">
            <Stat label="Active riders" value={n(d.riders_online)} note={`${n(d.riders_on_delivery)} on a delivery now`} />
            <Stat label="Average rating" value={d.rating_avg == null ? 'No ratings yet' : `${d.rating_avg} out of 5`} note={`From ${n(d.rating_count)} approved review${Number(d.rating_count) === 1 ? '' : 's'}`} />
            <Stat label="Average order value" value={formatMoney(d.avg_order_value)} note="Delivered orders only" />
            <Stat label="Open refunds" value={n(d.refunds_open)} note={`${formatMoney(d.refunds_open_amount)} waiting`} />
          </section>
        </>
      )}
    </>
  );
}
