import { useEffect, useState } from 'react';
import { Link } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';
import { useCart } from '../context/CartContext';
import { formatMoney } from '../utils/format';
import { placeholderFoodImage } from '../utils/placeholderImage';
import FoodReviews from './FoodReviews';

// A dish on the public menu. It shows the food only: no restaurant name, link or address.
export default function PublicFoodCard({ food }) {
  const { user, role, loading: authLoading } = useAuth();
  const { addItem } = useCart();
  const [status, setStatus] = useState('idle'); // idle | adding | added
  const [error, setError] = useState('');
  const [imgFailed, setImgFailed] = useState(false);
  const [showReviews, setShowReviews] = useState(false);

  useEffect(() => {
    if (status !== 'added') return undefined;
    const t = setTimeout(() => setStatus('idle'), 1500);
    return () => clearTimeout(t);
  }, [status]);

  async function onAdd() {
    setError('');
    setStatus('adding');
    const result = await addItem(food.id, 1);
    if (result.ok) setStatus('added');
    else {
      setStatus('idle');
      setError(result.error);
    }
  }

  let action = null;
  if (!authLoading && !user) {
    action = <Link className="btn btn-small" to="/login" state={{ from: '/' }}>Log in to order</Link>;
  } else if (role === 'customer') {
    action = (
      <button
        type="button"
        className="btn btn-small"
        onClick={onAdd}
        disabled={status === 'adding' || !food.orderable}
        title={food.orderable ? undefined : 'Not taking orders right now'}
        aria-label={`Add ${food.food_name} to cart`}
      >
        {status === 'adding' ? 'Adding…' : status === 'added' ? 'Added ✓' : food.orderable ? 'Add to cart' : 'Unavailable'}
      </button>
    );
  } // staff, admin and riders do not order

  const src = food.image_url || placeholderFoodImage(food);

  return (
    <article className="card dish-card">
      {imgFailed ? (
        <div className="card-img card-img-placeholder" aria-hidden="true">🍽️</div>
      ) : (
        <img className="card-img" src={src} alt={food.food_name} loading="lazy" onError={() => setImgFailed(true)} />
      )}
      <div className="card-body">
        {food.category && <span className="dish-tag">{food.category}</span>}
        <h3>{food.food_name}</h3>
        {food.description && <p className="muted dish-desc">{food.description}</p>}
        <button type="button" className="text-link dish-reviews" aria-expanded={showReviews} onClick={() => setShowReviews((v) => !v)}>
          {showReviews ? 'Hide reviews' : 'Reviews'}
        </button>
        {showReviews && <FoodReviews foodId={food.id} />}
        <div className="card-footer">
          <div>
            <p className="price">{formatMoney(food.price)}</p>
            {food.distance_km != null && <p className="muted small">{Number(food.distance_km)} km away</p>}
          </div>
          {action}
        </div>
        {error && <p className="field-error" role="alert">{error}</p>}
      </div>
    </article>
  );
}
