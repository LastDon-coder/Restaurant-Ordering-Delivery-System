import { useEffect, useState } from 'react';
import { NavLink, useLocation } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';

export const I = (d) => (
  <svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">{d}</svg>
);


// Dark sidebar + top bar around every admin page. Purely layout: the pages inside are unchanged,
// and the database still enforces who can do what.
export default function DashShell({ items, subtitle, topTitle, userName, userRole, above, children }) {
  const { signOut } = useAuth();
  const [open, setOpen] = useState(false);
  const { pathname } = useLocation();
  useEffect(() => setOpen(false), [pathname]);
  const name = userName;

  return (
    <div className="adm">
      <aside className={`adm-side${open ? ' is-open' : ''}`} aria-label={subtitle}>
        <div className="adm-logo">
          <span className="adm-mark" aria-hidden="true">V</span>
          <span><strong>Vmart</strong><small>{subtitle}</small></span>
        </div>
        <nav className="adm-nav">
          {items.map((it) => (
            <NavLink key={it.to} to={it.to} end={it.end}>{it.icon}{it.label}</NavLink>
          ))}
        </nav>
        {above}
        <div className="adm-user">
          <span className="adm-avatar" aria-hidden="true">{name.slice(0, 1).toUpperCase()}</span>
          <span className="adm-user-text"><strong>{name}</strong><small>{userRole}</small></span>
          <button type="button" className="adm-icon-btn" onClick={signOut} aria-label="Log out">
            {I(<><path d="M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4" /><path d="m16 17 5-5-5-5" /><path d="M21 12H9" /></>)}
          </button>
        </div>
      </aside>
      <div className="adm-main">
        <header className="adm-top">
          <button type="button" className="adm-menu-btn" onClick={() => setOpen((o) => !o)} aria-expanded={open} aria-label="Menu">
            {I(<><path d="M3 6h18" /><path d="M3 12h18" /><path d="M3 18h18" /></>)}
          </button>
          <span className="adm-top-title">{topTitle}</span>
          <NavLink to="/" className="adm-top-link">View site</NavLink>
        </header>
        <div className="adm-content">{children}</div>
      </div>
    </div>
  );
}
