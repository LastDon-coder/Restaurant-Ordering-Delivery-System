import { Outlet } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';
import { useRestaurant } from '../context/RestaurantContext';
import DashShell, { I } from './DashShell';
import { EmptyState, ErrorMessage, Loading } from './StateMessage';

const STATUS_TEXT = {
  pending: 'Your application is waiting for review. Your team gets access once it is approved.',
  rejected: 'This application was not approved.',
  suspended: 'This restaurant is suspended and is not taking orders.',
};

const ICON = {
  dash: I(<><rect x="3" y="3" width="7" height="9" rx="1.5" /><rect x="14" y="3" width="7" height="5" rx="1.5" /><rect x="14" y="12" width="7" height="9" rx="1.5" /><rect x="3" y="16" width="7" height="5" rx="1.5" /></>),
  orders: I(<><path d="M6 2 3 6v14a2 2 0 0 0 2 2h14a2 2 0 0 0 2-2V6l-3-4z" /><path d="M3 6h18" /><path d="M16 10a4 4 0 0 1-8 0" /></>),
  dispatch: I(<><circle cx="12" cy="12" r="9" /><path d="m15.5 8.5-2 5-5 2 2-5z" /></>),
  menu: I(<><path d="M4 3v8a3 3 0 0 0 3 3v7" /><path d="M7 3v8" /><path d="M10 3v8a3 3 0 0 1-3 3" /><path d="M17 21V3c-2.5 1.5-4 4-4 8v3h4" /></>),
  delivery: I(<><rect x="1" y="6" width="14" height="11" rx="1.5" /><path d="M15 9h4l3 3v5h-7" /><circle cx="6" cy="18" r="2" /><circle cx="18" cy="18" r="2" /></>),
  sales: I(<><rect x="2" y="6" width="20" height="13" rx="2" /><path d="M2 10h20" /><path d="M6 15h4" /></>),
  team: I(<><circle cx="9" cy="8" r="4" /><path d="M2 21v-1a6 6 0 0 1 6-6h2a6 6 0 0 1 6 6v1" /><path d="M16 4a4 4 0 0 1 0 8" /></>),
  reviews: I(<path d="m12 2 3.1 6.3 6.9 1-5 4.9 1.2 6.8L12 17.8 5.8 21l1.2-6.8-5-4.9 6.9-1z" />),
  settings: I(<><circle cx="12" cy="12" r="3" /><path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M4.9 19.1 7 17M17 7l2.1-2.1" /></>),
};

// Wraps the restaurant pages in the dark Vmart layout: picks the restaurant, shows its status, and the pages this role may use.
export default function RestaurantShell() {
  const { profile } = useAuth();
  const { restaurants, current, state, reload, select } = useRestaurant();

  if (state === 'loading' || state === 'idle') return <div className="container main"><Loading label="Loading your restaurant…" /></div>;
  if (state === 'error') return <div className="container main"><ErrorMessage message="Could not load your restaurant." onRetry={reload} /></div>;
  if (!current) return <div className="container main"><EmptyState title="You are not on a restaurant team">Ask an owner to add you, or apply to open your own restaurant.</EmptyState></div>;

  const canManage = current.member_role === 'owner' || current.member_role === 'manager';
  const live = current.status === 'active';
  const items = [
    { to: '/restaurant', end: true, label: 'Dashboard', icon: ICON.dash },
    { to: '/restaurant/orders', label: 'Orders', icon: ICON.orders },
    { to: '/restaurant/dispatch', label: 'Dispatch', icon: ICON.dispatch },
    canManage && { to: '/restaurant/menu', label: 'Menu', icon: ICON.menu },
    canManage && { to: '/restaurant/delivery', label: 'Delivery', icon: ICON.delivery },
    canManage && { to: '/restaurant/sales', label: 'Sales', icon: ICON.sales },
    canManage && { to: '/restaurant/team', label: 'Team', icon: ICON.team },
    { to: '/restaurant/reviews', label: 'Reviews', icon: ICON.reviews },
    { to: '/restaurant/settings', label: 'Settings', icon: ICON.settings },
  ].filter(Boolean);

  const picker = restaurants.length > 1 && (
    <label className="adm-picker">
      <span className="sr-only">Restaurant</span>
      <select value={current.id} onChange={(e) => select(Number(e.target.value))} aria-label="Restaurant">
        {restaurants.map((r) => <option key={r.id} value={r.id}>{r.name}</option>)}
      </select>
    </label>
  );

  return (
    <DashShell items={items} subtitle="Restaurant" topTitle={current.name} userName={profile?.first_name ?? 'Team'} userRole={`${current.name} · ${current.member_role}`} above={picker}>
      {!live && (
        <p className="form-error" role="status">
          {STATUS_TEXT[current.status]} {current.status_reason && `Reason: ${current.status_reason}`}
        </p>
      )}
      <Outlet context={{ restaurant: current, canManage, live, reload }} />
    </DashShell>
  );
}
