import { useEffect, useState } from 'react';
import { NavLink, useLocation } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';

const I = (d) => (
  <svg aria-hidden="true" width="20" height="20" viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" strokeLinejoin="round">{d}</svg>
);

const ITEMS = [
  { to: '/admin', end: true, label: 'Dashboard', icon: I(<><rect x="3" y="3" width="7" height="9" rx="1.5" /><rect x="14" y="3" width="7" height="5" rx="1.5" /><rect x="14" y="12" width="7" height="9" rx="1.5" /><rect x="3" y="16" width="7" height="5" rx="1.5" /></>) },
  { to: '/staff/orders', label: 'Orders', icon: I(<><path d="M6 2 3 6v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V6l-3-4z" /><path d="M3 6h18" /><path d="M16 10a4 4 0 0 1-8 0" /></>) },
  { to: '/admin/menu', label: 'Menu', icon: I(<><path d="M4 3v8a3 3 0 0 0 3 3v7" /><path d="M7 3v8" /><path d="M10 3v8a3 3 0 0 1-3 3" /><path d="M17 21V3c-2.5 1.5-4 4-4 8v3h4" /></>) },
  { to: '/admin/delivery', label: 'Delivery', icon: I(<><rect x="1" y="6" width="14" height="11" rx="1.5" /><path d="M15 9h4l3 3v5h-7" /><circle cx="6" cy="18" r="2" /><circle cx="18" cy="18" r="2" /></>) },
  { to: '/staff/reviews', label: 'Reviews', icon: I(<path d="m12 2 3.1 6.3 6.9 1-5 4.9 1.2 6.8L12 17.8 5.8 21l1.2-6.8-5-4.9 6.9-1z" />) },
  { to: '/admin/reports', label: 'Money', icon: I(<><rect x="2" y="6" width="20" height="13" rx="2" /><path d="M2 10h20" /><path d="M6 15h4" /></>) },
  { to: '/admin/refunds', label: 'Refunds', icon: I(<><path d="M3 12a9 9 0 1 0 3-6.7L3 8" /><path d="M3 3v5h5" /></>) },
  { to: '/admin/payments-review', label: 'Payments review', icon: I(<><path d="M12 2 4 5v6c0 5 3.4 9.3 8 11 4.6-1.7 8-6 8-11V5z" /><path d="m9 12 2 2 4-4" /></>) },
  { to: '/admin/restaurants', label: 'Restaurants', icon: I(<><path d="M3 9 4.5 4h15L21 9" /><path d="M4 9v11h16V9" /><path d="M9 20v-6h6v6" /></>) },
  { to: '/admin/users', label: 'Users', icon: I(<><circle cx="9" cy="8" r="4" /><path d="M2 21v-1a6 6 0 0 1 6-6h2a6 6 0 0 1 6 6v1" /><path d="M16 4a4 4 0 0 1 0 8" /></>) },
];

// Dark sidebar + top bar around every admin page. Purely layout: the pages inside are unchanged,
// and the database still enforces who can do what.
export default function AdminLayout({ children }) {
  const { profile, signOut } = useAuth();
  const [open, setOpen] = useState(false);
  const { pathname } = useLocation();
  useEffect(() => setOpen(false), [pathname]);
  const name = profile?.first_name ?? 'Admin';

  return (
    <div className="adm">
      <aside className={`adm-side${open ? ' is-open' : ''}`} aria-label="Admin">
        <div className="adm-logo">
          <span className="adm-mark" aria-hidden="true">V</span>
          <span><strong>Vmart</strong><small>Admin</small></span>
        </div>
        <nav className="adm-nav">
          {ITEMS.map((it) => (
            <NavLink key={it.to} to={it.to} end={it.end}>{it.icon}{it.label}</NavLink>
          ))}
        </nav>
        <div className="adm-user">
          <span className="adm-avatar" aria-hidden="true">{name.slice(0, 1).toUpperCase()}</span>
          <span className="adm-user-text"><strong>{name}</strong><small>Platform admin</small></span>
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
          <span className="adm-top-title">Vmart Admin</span>
          <NavLink to="/" className="adm-top-link">View site</NavLink>
        </header>
        <div className="adm-content">{children}</div>
      </div>
    </div>
  );
}
