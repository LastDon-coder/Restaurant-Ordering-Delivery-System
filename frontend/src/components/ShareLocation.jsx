import { useShareLocation } from '../hooks/useShareLocation';

// Shown on a rider's job once the food is picked up. Sharing is always the rider's own, visible choice.
export default function ShareLocation({ orderId }) {
  const { sharing, error, lastSentAt, start, stop } = useShareLocation(orderId);
  return (
    <div className="share-location">
      {!sharing ? (
        <>
          <button type="button" className="btn btn-small" onClick={start}>Share live location with the customer</button>
          <p className="muted small">Your phone will ask for permission. Only the customer, this restaurant and the platform admin can see it, and it is deleted when you finish the delivery.</p>
        </>
      ) : (
        <>
          <p className="sharing-now" role="status"><span className="live-dot sharing-dot" aria-hidden="true" /> Sharing your location{lastSentAt ? ` · last sent ${lastSentAt.toLocaleTimeString()}` : ' · getting your position…'}</p>
          <button type="button" className="btn btn-small btn-ghost" onClick={stop}>Stop sharing</button>
          <p className="muted small">Keep this page open while you ride, or sharing may pause.</p>
        </>
      )}
      {error && <p className="field-error" role="alert">{error}</p>}
    </div>
  );
}
