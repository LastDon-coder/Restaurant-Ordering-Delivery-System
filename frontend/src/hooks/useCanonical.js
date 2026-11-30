import { useEffect } from 'react';
import { useLocation } from 'react-router-dom';

// The public address of the site, no trailing slash. Change it when you get a custom domain
// (set VITE_SITE_URL in Vercel, or edit the fallback below).
const SITE = (import.meta.env.VITE_SITE_URL || 'https://restaurant-ordering-delivery.vercel.app').replace(/\/+$/, '');

// Pages that need a login or belong to the team: tell search engines not to index them (robots.txt only stops crawling).
const PRIVATE = ['/cart', '/checkout', '/orders', '/payment', '/staff', '/admin', '/rider', '/restaurant', '/apply',
  '/set-password', '/reset-password', '/forgot-password', '/login', '/register'];
const isPrivate = (path) => PRIVATE.some((p) => path === p || path.startsWith(`${p}/`));

// Keeps <link rel="canonical"> pointing at the current page's clean address.
// WHY here and not in index.html: this is a single-page app, so every route is served by the SAME index.html.
// A fixed canonical there would tell Google that /login and /register are duplicates of the menu page.
// The query string and #hash are dropped, so /?ref=ad and / count as one page.
export function useCanonical() {
  const { pathname } = useLocation();
  useEffect(() => {
    const path = pathname === '/' ? '/' : pathname.replace(/\/+$/, '');
    let link = document.head.querySelector('link[rel="canonical"]');
    if (!link) {
      link = document.createElement('link');
      link.setAttribute('rel', 'canonical');
      document.head.appendChild(link);
    }
    link.setAttribute('href', SITE + path);

    let robots = document.head.querySelector('meta[name="robots"]');
    if (isPrivate(path)) {
      if (!robots) { robots = document.createElement('meta'); robots.setAttribute('name', 'robots'); document.head.appendChild(robots); }
      robots.setAttribute('content', 'noindex, nofollow');
    } else if (robots) {
      robots.remove();
    }
  }, [pathname]);
}
