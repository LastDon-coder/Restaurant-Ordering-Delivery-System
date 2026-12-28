import { Link } from 'react-router-dom';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { useCart } from '../context/CartContext';
import { formatMoney } from '../utils/format';
import { useState } from 'react';

const MAX = 50;

export default function CartPage() {
  const { carts, loading, loadError, refresh } = useCart();
  if (loading && carts.length === 0) return <Loading label="Loading your cart…" />;
  if (loadError) return <ErrorMessage message={loadError} onRetry={refresh} />;
  if (carts.length === 0) {
    return (
      <EmptyState title="Your cart is empty">
        <Link to="/">Find a restaurant</Link>
      </EmptyState>
    );
  }
  return (
    <section>
      <h1>Your carts</h1>
      {carts.length > 1 && <p className="muted">Your food comes from {carts.length} kitchens, so it is split into {carts.length} carts. Each cart is ordered, paid and delivered separately.</p>}
      {carts.map((c, i) => <KitchenCart key={c.restaurant.id} cart={c} number={i + 1} total={carts.length} />)}
    </section>
  );
}

function KitchenCart({ cart, number, total }) {
  const { busy, setQuantity, removeItem } = useCart();
  const [error, setError] = useState('');

  async function change(action) {
    setError('');
    const result = await action();
    if (!result.ok) setError(result.error);
  }
  const { summary } = cart;
  const unavailable = cart.items.filter((i) => !i.is_available);

  return (
    <div className="restaurant-cart">
      {total > 1 && <h2>Cart {number} of {total}</h2>}
      {!cart.restaurant.is_open && <p className="form-error" role="status">The kitchen for this cart is closed right now. You can order when it opens.</p>}
      {unavailable.length > 0 && (
        <p className="form-error" role="alert">
          {unavailable.map((i) => i.food_name).join(', ')} {unavailable.length > 1 ? 'are' : 'is'} no longer available. Remove{' '}
          {unavailable.length > 1 ? 'them' : 'it'} to continue.
        </p>
      )}
      {error && (
        <p className="form-error" role="alert">
          {error}
        </p>
      )}

      <ul className="cart-list" aria-busy={busy}>
        {cart.items.map((item) => (
          <li key={item.id} className={`cart-line ${item.is_available ? '' : 'cart-line-off'}`}>
            <div className="cart-info">
              <h3>{item.food_name}</h3>
              <p className="muted">
                {formatMoney(item.price)} each{!item.is_available && ' · unavailable'}
              </p>
            </div>
            <div className="stepper" role="group" aria-label={`Quantity of ${item.food_name}`}>
              <button
                type="button"
                className="btn btn-ghost btn-small"
                aria-label="Decrease quantity"
                disabled={busy || item.quantity <= 1}
                onClick={() => change(() => setQuantity(item.id, item.quantity - 1))}
              >
                −
              </button>
              <span className="qty" aria-live="polite">
                {item.quantity}
              </span>
              <button
                type="button"
                className="btn btn-ghost btn-small"
                aria-label="Increase quantity"
                disabled={busy || item.quantity >= MAX || !item.is_available}
                onClick={() => change(() => setQuantity(item.id, item.quantity + 1))}
              >
                +
              </button>
            </div>
            <p className="line-total">{formatMoney(item.line_total)}</p>
            <button
              type="button"
              className="link-button"
              disabled={busy}
              onClick={() => change(() => removeItem(item.id))}
              aria-label={`Remove ${item.food_name}`}
            >
              Remove
            </button>
          </li>
        ))}
      </ul>

      <dl className="summary">
        <div>
          <dt>Subtotal</dt>
          <dd>{formatMoney(summary.subtotal)}</dd>
        </div>
        <div>
          <dt>Delivery from</dt>
          <dd>{formatMoney(summary.delivery_fee)}</dd>
        </div>
        <div className="summary-total">
          <dt>Total</dt>
          <dd>{formatMoney(summary.total)}</dd>
        </div>
      </dl>
      <p className="muted small">The delivery fee depends on your area and is confirmed at checkout. Prices are confirmed again when you place the order.</p>
      {unavailable.length > 0 || !cart.restaurant.is_open ? (
        <button type="button" className="btn" disabled>Checkout</button>
      ) : (
        <Link className="btn" to={`/checkout/${cart.restaurant.id}`}>Checkout</Link>
      )}
    </div>
  );
}
