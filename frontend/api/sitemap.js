// Vercel serverless function: GET /sitemap.xml (see the rewrite in vercel.json).
// WHY a function and not a file: the list of restaurants changes as restaurants are approved or suspended. This reads the
// same public list the home page uses (list_restaurants: active restaurants only, no private data) and builds the XML.
// Needs the existing project env vars VITE_SUPABASE_URL and VITE_SUPABASE_PUBLISHABLE_KEY (both public values).
const SITE = (process.env.VITE_SITE_URL || 'https://restaurant-ordering-delivery.vercel.app').replace(/\/+$/, '');

const xmlEscape = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' }[c]));
const url = (path) => `  <url><loc>${xmlEscape(SITE + path)}</loc></url>`;

async function liveSlugs() {
  const base = process.env.VITE_SUPABASE_URL;
  const key = process.env.VITE_SUPABASE_PUBLISHABLE_KEY;
  if (!base || !key) return [];
  const res = await fetch(`${base.replace(/\/+$/, '')}/rest/v1/rpc/list_restaurants`, {
    method: 'POST',
    headers: { apikey: key, Authorization: `Bearer ${key}`, 'Content-Type': 'application/json' },
    body: JSON.stringify({ p_search: null }),
    signal: AbortSignal.timeout(8000),
  });
  if (!res.ok) throw new Error(`list_restaurants ${res.status}`);
  const rows = await res.json();
  // Slugs are validated before they go in a URL: lower-case letters, digits and dashes only.
  return rows.map((r) => r.slug).filter((s) => typeof s === 'string' && /^[a-z0-9][a-z0-9-]{0,80}$/.test(s));
}

export default async function handler(req, res) {
  let slugs = [];
  let failed = false;
  try { slugs = await liveSlugs(); } catch (e) { failed = true; console.error('sitemap: could not read restaurants', e); }
  const pages = ['/', '/nearby', ...slugs.map((s) => `/r/${s}`)];
  const xml = `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">\n${pages.map(url).join('\n')}\n</urlset>\n`;
  res.setHeader('Content-Type', 'application/xml; charset=utf-8');
  // Cached an hour at the edge; a failed read is not cached for long, so it heals itself.
  res.setHeader('Cache-Control', failed ? 'public, s-maxage=60' : 'public, s-maxage=3600, stale-while-revalidate=86400');
  res.status(200).send(xml);
}
