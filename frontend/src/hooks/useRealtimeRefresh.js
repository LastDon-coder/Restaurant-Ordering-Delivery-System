import { useEffect, useRef, useState } from 'react';
import { supabase } from '../services/supabase';

/**
 * Re-run `onChange` whenever a watched table changes (Supabase Realtime), instead of polling every few seconds.
 *
 * specs: [{ table: 'orders', filter: 'restaurant_id=eq.3' }, ...]  (filter optional; Row Level Security still decides
 *        which rows this user may receive, the filter only narrows it).
 * The event itself is only a nudge: callers re-read the data through their normal query, so nothing here trusts the payload.
 *
 * Safety nets, because a websocket can drop silently (phone sleeps, bad network):
 *   - refresh again every time the channel (re)connects, and when the tab becomes visible again;
 *   - slow background refresh while live, faster while offline.
 * Returns 'live' | 'connecting' | 'offline' for a small status indicator.
 */
export function useRealtimeRefresh(specs, onChange, { enabled = true, liveEveryMs = 120000, offlineEveryMs = 20000 } = {}) {
  const [status, setStatus] = useState('connecting');
  const latest = useRef(onChange);
  useEffect(() => { latest.current = onChange; });
  const specKey = JSON.stringify(specs);

  useEffect(() => {
    if (!enabled) return undefined;
    let timer = null;
    let closed = false;
    const nudge = () => {                       // coalesce a burst of events (e.g. an order + its delivery) into one reload
      clearTimeout(timer);
      timer = setTimeout(() => { if (!closed) latest.current(true); }, 300);
    };

    const channel = supabase.channel(`rt-${Math.random().toString(36).slice(2)}`);
    for (const s of JSON.parse(specKey)) {
      channel.on('postgres_changes', { event: '*', schema: 'public', table: s.table, ...(s.filter ? { filter: s.filter } : {}) }, nudge);
    }
    channel.subscribe((s) => {
      if (closed) return;
      if (s === 'SUBSCRIBED') { setStatus('live'); nudge(); }          // also catches anything missed before/while reconnecting
      else if (s === 'CHANNEL_ERROR' || s === 'TIMED_OUT' || s === 'CLOSED') setStatus('offline');
    });

    const onVisible = () => { if (document.visibilityState === 'visible') nudge(); };
    document.addEventListener('visibilitychange', onVisible);
    return () => {
      closed = true;
      clearTimeout(timer);
      document.removeEventListener('visibilitychange', onVisible);
      supabase.removeChannel(channel);
    };
  }, [specKey, enabled]);

  // Background safety-net refresh (slow while live, quicker while the connection is down).
  useEffect(() => {
    if (!enabled) return undefined;
    const t = setInterval(() => latest.current(true), status === 'live' ? liveEveryMs : offlineEveryMs);
    return () => clearInterval(t);
  }, [status, enabled, liveEveryMs, offlineEveryMs]);

  return enabled ? status : 'connecting';
}
