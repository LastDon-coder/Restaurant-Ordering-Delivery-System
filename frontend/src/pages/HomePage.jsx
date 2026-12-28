import { useCallback, useEffect, useRef, useState } from 'react';
import PublicFoodCard from '../components/PublicFoodCard';
import { EmptyState, ErrorMessage, Loading } from '../components/StateMessage';
import { usePageMeta } from '../hooks/usePageMeta';
import { listPublicCategories, listPublicFoods } from '../services/publicMenuService';
import { HERO_IMAGE } from '../utils/placeholderImage';

const PAGE_SIZE = 12;

export default function HomePage() {
  usePageMeta({ title: 'Vmart', description: 'Browse dishes from kitchens near you and order food online for delivery.' });

  const [search, setSearch] = useState('');
  const [query, setQuery] = useState('');            // debounced copy of search
  const [category, setCategory] = useState('');      // '' = all
  const [sort, setSort] = useState('newest');
  const [coords, setCoords] = useState(null);        // { lat, lng } once the customer allows location
  const [locState, setLocState] = useState('idle');  // idle | asking | denied
  const [categories, setCategories] = useState([]);
  const [feed, setFeed] = useState({ items: [], hasMore: false, loading: true, loadingMore: false, error: null });
  const [attempt, setAttempt] = useState(0);
  const requestId = useRef(0);

  useEffect(() => {
    const t = setTimeout(() => setQuery(search.trim()), 300);
    return () => clearTimeout(t);
  }, [search]);

  useEffect(() => {
    listPublicCategories().then(setCategories).catch((e) => console.error(e)); // chips are optional, the menu still works
  }, []);

  // First page whenever a filter changes.
  useEffect(() => {
    const id = ++requestId.current;
    setFeed((f) => ({ ...f, loading: true, error: null }));
    listPublicFoods({ search: query, category, sort, lat: coords?.lat, lng: coords?.lng, limit: PAGE_SIZE, offset: 0 })
      .then((r) => { if (id === requestId.current) setFeed({ items: r.items, hasMore: r.has_more, loading: false, loadingMore: false, error: null }); })
      .catch((e) => {
        console.error(e);
        if (id === requestId.current) setFeed({ items: [], hasMore: false, loading: false, loadingMore: false, error: 'Could not load dishes. Please try again.' });
      });
  }, [query, category, sort, coords, attempt]);

  const loadMore = useCallback(() => {
    const id = ++requestId.current;
    setFeed((f) => ({ ...f, loadingMore: true, error: null }));
    listPublicFoods({ search: query, category, sort, lat: coords?.lat, lng: coords?.lng, limit: PAGE_SIZE, offset: feed.items.length })
      .then((r) => { if (id === requestId.current) setFeed((f) => ({ items: [...f.items, ...r.items], hasMore: r.has_more, loading: false, loadingMore: false, error: null })); })
      .catch((e) => {
        console.error(e);
        if (id === requestId.current) setFeed((f) => ({ ...f, loadingMore: false, error: 'Could not load more dishes.' }));
      });
  }, [query, category, sort, coords, feed.items.length]);

  function useMyLocation() {
    if (!navigator.geolocation) { setLocState('denied'); return; }
    setLocState('asking');
    navigator.geolocation.getCurrentPosition(
      (pos) => {
        setCoords({ lat: pos.coords.latitude, lng: pos.coords.longitude }); // kept in memory only
        setSort('nearest');
        setLocState('idle');
      },
      () => setLocState('denied'),
      { enableHighAccuracy: false, timeout: 10000, maximumAge: 300000 },
    );
  }

  const locLabel = coords ? 'Near you' : locState === 'asking' ? 'Locating…' : 'Port Harcourt';

  return (
    <div className="home">
      <section className="home-hero" style={{ backgroundImage: `linear-gradient(rgba(20,14,10,.6), rgba(20,14,10,.6)), url(${HERO_IMAGE})` }}>
        <span className="home-badge">Fresh dishes added daily</span>
        <h1>Great food,<br /><span>delivered fast.</span></h1>
        <p>Browse dishes from every kitchen near you. Pay securely and watch your order arrive, live.</p>
        <form className="home-search" role="search" onSubmit={(e) => { e.preventDefault(); setQuery(search.trim()); }}>
          <button type="button" className="home-loc" onClick={useMyLocation} disabled={locState === 'asking' || Boolean(coords)} aria-label={coords ? 'Using your location' : 'Use my location to find nearby dishes'}>
            <span aria-hidden="true">📍</span> {locLabel}
          </button>
          <label className="home-input">
            <span className="sr-only">Search dishes</span>
            <input type="search" value={search} onChange={(e) => setSearch(e.target.value)} placeholder="Search dishes, e.g. jollof, suya" maxLength={60} />
          </label>
          <button type="submit" className="btn">Find food</button>
        </form>
        {locState === 'denied' && <p className="home-note" role="status">Location is off, so dishes are not sorted by distance. You can allow it in your browser settings.</p>}
        <ul className="home-points">
          <li>Live order tracking</li>
          <li>Secure payment</li>
          <li>Delivered to your door</li>
        </ul>
      </section>

      <div className="home-toolbar">
        <div className="home-chips" role="group" aria-label="Categories">
          <button type="button" className="home-chip" aria-pressed={category === ''} onClick={() => setCategory('')}>All</button>
          {categories.map((c) => (
            <button key={c.name} type="button" className="home-chip" aria-pressed={category === c.name} onClick={() => setCategory(category === c.name ? '' : c.name)}>
              {c.name}
            </button>
          ))}
        </div>
        <div className="home-heading">
          <div>
            <h2>Popular dishes</h2>
            <p className="muted">From every kitchen near you</p>
          </div>
          <label className="home-sort">
            Sort by
            <select value={sort} onChange={(e) => setSort(e.target.value)}>
              {coords && <option value="nearest">Nearest</option>}
              <option value="newest">Newest</option>
              <option value="price_asc">Price: low to high</option>
              <option value="price_desc">Price: high to low</option>
            </select>
          </label>
        </div>
      </div>

      {feed.loading && feed.items.length === 0 ? (
        <Loading label="Finding dishes…" />
      ) : feed.error && feed.items.length === 0 ? (
        <ErrorMessage message={feed.error} onRetry={() => setAttempt((n) => n + 1)} />
      ) : feed.items.length === 0 ? (
        <EmptyState title={query || category ? 'No dishes match your search' : 'No dishes yet'}>
          {query || category ? 'Try a different word or category.' : 'Please check back soon.'}
        </EmptyState>
      ) : (
        <>
          <div className="grid home-grid" aria-busy={feed.loading}>
            {feed.items.map((f) => <PublicFoodCard key={f.id} food={f} />)}
          </div>
          {feed.error && <p className="field-error" role="alert">{feed.error}</p>}
          {feed.hasMore && (
            <p className="home-more">
              <button type="button" className="btn btn-ghost" onClick={loadMore} disabled={feed.loadingMore}>
                {feed.loadingMore ? 'Loading…' : 'Load more dishes'}
              </button>
            </p>
          )}
        </>
      )}
    </div>
  );
}
