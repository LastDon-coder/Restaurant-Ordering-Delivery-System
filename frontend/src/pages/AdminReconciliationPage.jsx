import { useCallback, useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import AdminNav from '../components/AdminNav';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { adminPaymentReconciliation } from '../services/reconciliationService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';
import { statusLabel } from '../utils/orders';

// What each flag means and what to do about it. Nothing on this page changes money; refunds happen on the Refunds tab.
const ISSUES = {
  amount_mismatch: { title: 'Amount does not match', pill: 'pill-cancelled', help: 'The order was marked paid, but the paid amount differs from the order total. Check the transaction in Paystack before you do anything else.' },
  paid_order_closed: { title: 'Paid, but the order is closed', pill: 'pill-cancelled', help: 'The customer paid, then the order was cancelled, rejected or failed. Usually this needs a refund.' },
  stale_pending: { title: 'Pending for over an hour', pill: 'pill-wait', help: 'The customer started paying but no confirmation arrived. Often an abandoned checkout; check Paystack if the customer says they paid.' },
  multiple_attempts: { title: 'Several payment attempts', pill: 'pill-wait', help: 'Paid, but the customer tried more than once. Confirm in Paystack that they were not charged twice.' },
};
const RANGES = [7, 30, 90];

function Row({ p }) {
  const info = ISSUES[p.issue] ?? { title: statusLabel(p.issue), pill: 'pill-wait', help: '' };
  return (
    <li className="order-card">
      <div className="order-head"><strong>Order #{p.order_id}</strong><span className={`pill ${info.pill}`}>{info.title}</span></div>
      <p className="small">
        Payment {statusLabel(p.payment_status)} · order {statusLabel(p.order_status)} · paid {formatMoney(p.paid_amount)} of {formatMoney(p.order_total)} ·
        {' '}{p.attempts} attempt{p.attempts === 1 ? '' : 's'} · started {new Date(p.created_at).toLocaleString()}
      </p>
      <p className="small muted">Reference: <code>{p.reference ?? '—'}</code></p>
      {info.help && <p className="small">{info.help}</p>}
      {p.payment_status === 'paid' && <div className="inline-actions"><Link className="btn btn-small btn-ghost" to="/admin/refunds">Go to Refunds</Link></div>}
    </li>
  );
}

export default function AdminReconciliationPage() {
  const [days, setDays] = useState(30);
  const [rows, setRows] = useState([]);
  const [state, setState] = useState('loading');
  const [error, setError] = useState('');
  const load = useCallback(async () => {
    setState('loading');
    try { setRows(await adminPaymentReconciliation(days)); setState('ready'); }
    catch (e) { console.error(e); setError(friendlyDbError(e)); setState('error'); }
  }, [days]);
  useEffect(() => { load(); }, [load]);

  return (
    <section>
      <AdminNav />
      <h1>Payments to review</h1>
      <p className="muted small">Online (Paystack) payments that look wrong. This list is read-only: it never moves money. Cash orders are not included.</p>
      <div className="report-filter">
        <label>Show the last
          <select value={days} onChange={(e) => setDays(Number(e.target.value))} aria-label="Time range">
            {RANGES.map((d) => <option key={d} value={d}>{d} days</option>)}
          </select>
        </label>
        <button type="button" className="btn btn-small btn-ghost" onClick={load} disabled={state === 'loading'}>Refresh</button>
      </div>
      {state === 'loading' && <Loading label="Checking payments…" />}
      {state === 'error' && <ErrorMessage message={error} onRetry={load} />}
      {state === 'ready' && rows.length === 0 && <EmptyState title="Nothing to review">{`No problem payments in the last ${days} days.`}</EmptyState>}
      {state === 'ready' && rows.length > 0 && (
        <>
          <p className="small"><strong>{rows.length}</strong> payment{rows.length === 1 ? '' : 's'} need a look.</p>
          <ul className="cart-list">{rows.map((p) => <Row key={p.payment_id} p={p} />)}</ul>
        </>
      )}
    </section>
  );
}
