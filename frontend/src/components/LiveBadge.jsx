// Tiny connection indicator for screens that update by themselves.
export default function LiveBadge({ status }) {
  const text = status === 'live' ? 'Live' : status === 'offline' ? 'Reconnecting…' : 'Connecting…';
  return (
    <span className={`live-badge live-${status}`} role="status" aria-live="polite" title={status === 'live' ? 'This page updates by itself' : 'Checking for updates every few seconds'}>
      <span className="live-dot" aria-hidden="true" />{text}
    </span>
  );
}
