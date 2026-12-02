import { useEffect } from 'react';

const PLATFORM = 'Restaurant';
const DEFAULT_TITLE = PLATFORM;
const DEFAULT_DESC = 'Order food online for delivery.';

function setMeta(attr, key, content) {
  let el = document.head.querySelector(`meta[${attr}="${key}"]`);
  if (!content) { if (el) el.remove(); return; }
  if (!el) { el = document.createElement('meta'); el.setAttribute(attr, key); document.head.appendChild(el); }
  el.setAttribute('content', content);
}

// Sets the page <title>, description, Open Graph / Twitter tags and (optionally) schema.org JSON-LD for the current page.
// WHY here: this is a single-page app, so index.html is the same for every route. Search engines that run JavaScript
// (Google, Bing) read what this sets; the values go back to the defaults when the page is left.
// Pass { title: null } while data is still loading to leave the previous values alone.
export function usePageMeta({ title, description, image, jsonLd, noindex } = {}) {
  const ld = jsonLd ? JSON.stringify(jsonLd) : '';
  useEffect(() => {
    if (!title) return undefined;
    const full = title === PLATFORM ? title : `${title} | ${PLATFORM}`;
    const desc = (description || DEFAULT_DESC).replace(/\s+/g, ' ').trim().slice(0, 160);
    document.title = full;
    setMeta('name', 'description', desc);
    setMeta('property', 'og:title', full);
    setMeta('property', 'og:description', desc);
    setMeta('property', 'og:type', 'website');
    setMeta('property', 'og:site_name', PLATFORM);
    setMeta('property', 'og:image', image || '');
    setMeta('name', 'twitter:card', image ? 'summary_large_image' : 'summary');
    if (noindex) setMeta('name', 'robots', 'noindex, nofollow');
    let script = null;
    if (ld) {
      script = document.createElement('script');
      script.type = 'application/ld+json';
      script.textContent = ld;           // JSON.stringify output is data, never executed
      document.head.appendChild(script);
    }
    return () => {
      document.title = DEFAULT_TITLE;
      setMeta('name', 'description', DEFAULT_DESC);
      ['og:title', 'og:description', 'og:type', 'og:site_name', 'og:image'].forEach((k) => setMeta('property', k, ''));
      setMeta('name', 'twitter:card', '');
      if (noindex) setMeta('name', 'robots', '');
      if (script) script.remove();
    };
  }, [title, description, image, ld, noindex]);
}
