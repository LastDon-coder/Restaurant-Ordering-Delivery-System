import { useCallback, useEffect, useRef, useState } from 'react';
import { useAuth } from '../context/AuthContext';
import { useRealtimeRefresh } from '../hooks/useRealtimeRefresh';
import { getMyOffers, riderRespondOffer } from '../services/dispatchService';
import { friendlyDbError } from '../utils/errors';
import { formatMoney } from '../utils/format';

function Offer({ offer, stamp, onAnswered, onExpired }) {
  const [now, setNow] = useState(() => Date.now());
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  useEffect(() => { const t = setInterval(() => setNow(Date.now()), 1000); return () => clearInterval(t); }, []);
  const left = Math.max(0, offer.seconds_left - Math.floor((now - stamp) / 1000));
  useEffect(() => { if (left === 0) onExpired(); }, [left, onExpired]);

  async function answer(accept) {
    setBusy(true); setError('');
    try { await riderRespondOffer(offer.id, accept); await onAnswered(accept); }
    catch (e) { console.error(e); setError(friendlyDbError(e)); setBusy(false); }
  }
  const r = offer.restaurant;
  return (
    <li className="order-card offer-card" aria-live="polite">
      <div className="order-head">
        <strong>New delivery request</strong>
        <span className={`pill ${left <= 30 ? 'pill-failed' : 'pill-wait'}`} role="timer">{Math.floor(left / 60)}:{String(left % 60).padStart(2, '0')} left</span>
      </div>
      <p><strong>Pick up from {r.name}</strong>{r.address ? `, ${r.address}` : ''}</p>
      <p className="small">About <strong>{offer.eta_minutes} min</strong> to reach the restaurant ({offer.distance_km} km) · Delivery fee {formatMoney(offer.delivery_fee)}</p>
      <p className="muted small">{offer.auto ? 'The previous rider did not accept, so this came to you next.' : 'The restaurant chose you.'} If you do not answer in time it goes to the next rider. The customer&apos;s details appear after you accept.</p>
      <div className="inline-actions">
        <button type="button" className="btn" disabled={busy || left === 0} onClick={() => answer(true)}>Accept</button>
        <button type="button" className="btn btn-ghost" disabled={busy || left === 0} onClick={() => answer(false)}>Decline</button>
      </div>
      {error && <p className="field-error" role="alert">{error}</p>}
    </li>
  );
}

// Job offers for an online rider. Appears instantly (Realtime nudge) and is re-checked every few seconds as a safety net.
export default function OfferCards({ enabled, onAccepted }) {
  const { profile } = useAuth();
  const [offers, setOffers] = useState([]);
  const [stamp, setStamp] = useState(Date.now());
  const [error, setError] = useState('');
  const gone = useRef(false);

  const load = useCallback(async () => {
    try { const o = await getMyOffers(); if (!gone.current) { setOffers(o); setStamp(Date.now()); setError(''); } }
    catch (e) { console.error(e); if (!gone.current) setError(friendlyDbError(e)); }
  }, []);
  useEffect(() => { gone.current = false; return () => { gone.current = true; }; }, []);
  useEffect(() => { if (enabled) load(); else setOffers([]); }, [enabled, load]);

  useRealtimeRefresh(
    [{ table: 'delivery_offers', filter: `rider_id=eq.${profile?.id}` }], load,
    { enabled: Boolean(enabled && profile?.id), liveEveryMs: 8000, offlineEveryMs: 4000 },
  );

  if (!enabled) return null;
  return (
    <>
      {error && <p className="field-error" role="alert">{error}</p>}
      {offers.length > 0 && (
        <ul className="cart-list" aria-label="Delivery requests">
          {offers.map((o) => <Offer key={o.id} offer={o} stamp={stamp} onExpired={load} onAnswered={async (accepted) => { await load(); if (accepted) await onAccepted?.(); }} />)}
        </ul>
      )}
    </>
  );
}
