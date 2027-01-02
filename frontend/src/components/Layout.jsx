import { Link, NavLink, Outlet, useLocation } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';
import { useCart } from '../context/CartContext';
import { useCanonical } from '../hooks/useCanonical';

export default function Layout() {
  const { user, profile, role, loading, signOut } = useAuth();
  const { count } = useCart();
  useCanonical();
  const { pathname } = useLocation();
  // The platform admin and restaurant teams get their own dark layout (sidebar + top bar) instead of the customer header.
  if ((role === 'admin' && /^\/(admin|staff)(\/|$)/.test(pathname)) || (role === 'staff' && /^\/restaurant(\/|$)/.test(pathname))) return <Outlet />;

  return (
    <>
      <header className="site-header">
        <div className="container header-row">
          <Link to="/" className="brand">
            🍲 Vmart
          </Link>
          <nav className="nav" aria-label="Main">
            <NavLink to="/" end>
              Food
            </NavLink>
            {!loading && !user && (
              <>
                <NavLink to="/login">Log in</NavLink>
                <NavLink to="/register" className="btn btn-small">
                  Sign up
                </NavLink>
              </>
            )}
            {role === 'customer' && <NavLink to="/orders" end>My orders</NavLink>}
            {role === 'customer' && <NavLink to="/apply">Open a restaurant</NavLink>}
            {role === 'admin' && <NavLink to="/staff/orders">Orders</NavLink>}
            {role === 'staff' && <NavLink to="/restaurant/orders">Orders</NavLink>}
            {role === 'staff' && <NavLink to="/restaurant">My restaurant</NavLink>}
            {role === 'admin' && <NavLink to="/admin">Admin</NavLink>}
            {role === 'rider' && <NavLink to="/rider">Deliveries</NavLink>}
            {role === 'customer' && (
              <NavLink to="/cart" aria-label={`Cart, ${count} items`}>
                Cart{count > 0 && <span className="badge">{count}</span>}
              </NavLink>
            )}
            {user && (
              <>
                <span className="nav-user">Hi, {profile?.first_name ?? 'there'}</span>
                <button type="button" className="btn btn-ghost btn-small" onClick={signOut}>
                  Log out
                </button>
              </>
            )}
          </nav>
        </div>
      </header>
      <main className="container main">
        <Outlet />
      </main>
      <footer className="site-footer">
        <div className="container">© {new Date().getFullYear()} Vmart</div>
      </footer>
    </>
  );
}
