// Vercel serverless function: GET /sitemap.xml (see the rewrite in vercel.json).
// Restaurant names and pages are not public, so this lists only the home page (the public dish menu).
const SITE = (process.env.VITE_SITE_URL || 'https://restaurant-ordering-delivery.vercel.app').replace(/\/+$/, '');

const xmlEscape = (s) => String(s).replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' }[c]));
const url = (path) => `  <url><loc>${xmlEscape(SITE + path)}</loc></url>`;

export default function handler(req, res) {
  const xml = `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${url('/')}
</urlset>
`;
  res.setHeader('Content-Type', 'application/xml; charset=utf-8');
  res.setHeader('Cache-Control', 'public, s-maxage=3600, stale-while-revalidate=86400');
  res.status(200).send(xml);
}
