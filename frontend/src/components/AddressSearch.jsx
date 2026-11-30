import { useEffect, useId, useRef, useState } from 'react';
import { newSessionToken, searchAddress } from '../services/geoService';

// Type an address, pick a suggestion. Suggestions come from Google Places through our server (the key stays there).
// onSelect({ place_id, text, session }) fires when one is picked.
export default function AddressSearch({ onSelect, label = 'Search for an address', placeholder = 'e.g. 12 Aba Road, Port Harcourt', bias, disabled }) {
  const listId = useId();
  const [text, setText] = useState('');
  const [items, setItems] = useState([]);
  const [status, setStatus] = useState('idle');      // idle | loading | error
  const [error, setError] = useState('');
  const [active, setActive] = useState(-1);
  const [open, setOpen] = useState(false);
  const session = useRef(newSessionToken());
  const seq = useRef(0);

  useEffect(() => {
    const q = text.trim();
    if (q.length < 3) { setItems([]); setStatus('idle'); setError(''); return undefined; }
    const mine = ++seq.current;
    const t = setTimeout(async () => {
      setStatus('loading'); setError('');
      try {
        const found = await searchAddress(q, session.current, bias);
        if (mine !== seq.current) return;            // a newer search is already running
        setItems(found); setActive(-1); setOpen(true); setStatus('idle');
      } catch (e) {
        if (mine !== seq.current) return;
        setItems([]); setStatus('error'); setError(e.message || 'Address search is unavailable. Please try again.');
      }
    }, 350);
    return () => clearTimeout(t);
  }, [text, bias]);

  function pick(item) {
    onSelect?.({ place_id: item.place_id, text: item.text, session: session.current });
    setText(item.text); setOpen(false); setItems([]);
    session.current = newSessionToken();             // the next search is a new billing session
    seq.current += 1;
  }

  function onKeyDown(e) {
    if (!open || items.length === 0) return;
    if (e.key === 'ArrowDown') { e.preventDefault(); setActive((i) => (i + 1) % items.length); }
    else if (e.key === 'ArrowUp') { e.preventDefault(); setActive((i) => (i <= 0 ? items.length - 1 : i - 1)); }
    else if (e.key === 'Enter' && active >= 0) { e.preventDefault(); pick(items[active]); }
    else if (e.key === 'Escape') setOpen(false);
  }

  return (
    <div className="addr">
      <label>
        {label}
        <input
          type="search" role="combobox" aria-expanded={open && items.length > 0} aria-controls={listId} aria-autocomplete="list"
          aria-activedescendant={active >= 0 ? `${listId}-${active}` : undefined}
          value={text} onChange={(e) => { setText(e.target.value); setOpen(true); }} onKeyDown={onKeyDown}
          placeholder={placeholder} maxLength={120} autoComplete="off" disabled={disabled}
        />
      </label>
      {status === 'loading' && <p className="muted small" role="status">Searching…</p>}
      {status === 'error' && <p className="field-error" role="alert">{error}</p>}
      {open && items.length > 0 && (
        <ul className="addr-list" id={listId} role="listbox">
          {items.map((it, i) => (
            <li key={it.place_id} id={`${listId}-${i}`} role="option" aria-selected={i === active}
                className={i === active ? 'addr-item addr-active' : 'addr-item'}
                onMouseDown={(e) => { e.preventDefault(); pick(it); }}>
              <strong>{it.main}</strong> <span className="muted small">{it.secondary}</span>
            </li>
          ))}
        </ul>
      )}
      {open && status === 'idle' && items.length === 0 && text.trim().length >= 3 && <p className="muted small">No matching address. Try adding the area or city.</p>}
    </div>
  );
}
