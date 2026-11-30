# Google Maps Platform setup (near-me page + rider dispatch)

Everything works **without** Google except address search and real driving times:

| Feature | Without Google | With Google |
|---|---|---|
| Near-me page (distance, ETA) | Works (straight-line maths in the database) | Same |
| Restaurant owner pin by address | Not available (503 "not configured") | Address search, server geocodes and saves the pin |
| Customer "search an address" fallback | Not available | Works |
| Rider ranking | Straight-line estimate (marked "estimate") | Real driving time with traffic (Routes API) |
| Dispatch map | Leaflet + OpenStreetMap | Google map (optional) |

## 1. Project and billing
1. Open https://console.cloud.google.com, create a project (e.g. `restaurant-ordering`).
2. Billing -> link a billing account (required by Google even for the free monthly credit).
3. **Set a budget alert first**: Billing -> Budgets & alerts -> budget (e.g. 20 USD) with alerts at 50 / 90 / 100 %.
4. APIs & Services -> Library -> enable: **Maps JavaScript API** (only if you want the Google map), **Places API (New)**, **Routes API**.

## 2. Two keys (never one)
**Server key** (secret, never in the frontend or Git)
- Credentials -> Create credentials -> API key -> name `restaurant-server`.
- Application restrictions: *None* (Supabase Edge Function IPs are not fixed). API restrictions: **Places API (New)** and **Routes API** only.
- Store it as a Supabase secret (Dashboard -> Edge Functions -> Secrets, or `supabase secrets set`):
  `GOOGLE_MAPS_SERVER_KEY=...`
- The `geo` Edge Function is the only code that uses it.

**Browser key** (public by design, so restrict it hard; optional)
- Name `restaurant-browser`. Application restrictions: **Websites (HTTP referrers)**: `https://restaurant-ordering-delivery.vercel.app/*` (add your custom domain and `http://localhost:5173/*` for development).
- API restrictions: **Maps JavaScript API** only.
- Vercel -> Project -> Settings -> Environment Variables: `VITE_GOOGLE_MAPS_BROWSER_KEY=...`, then redeploy.
- Leave it unset to keep the OpenStreetMap map.

## 3. Optional Supabase secrets (cost control)
| Secret | Default | Meaning |
|---|---|---|
| `GEO_REGION` | `ng` | Bias for address search (country code) |
| `GEO_DAILY_AUTOCOMPLETE` | 5000 | Global daily cap on address-search calls |
| `GEO_DAILY_PLACE` | 2000 | Daily cap on place-detail calls |
| `GEO_DAILY_ROUTES` | 3000 | Daily cap on route-matrix calls |

Per-user/IP limits are built in (address search 30/min, place 20/min, pin save 10/min, rank riders 20/min). When a daily cap is hit the function answers 429 and ranking falls back to the estimate, so a runaway cost is not possible from the app. Also set Google quotas (APIs & Services -> each API -> Quotas) slightly above your daily caps.

## 4. Check it works
1. Restaurant owner: Restaurant -> Settings -> Listing. Search an address, pick it, **Save location**. The pin appears; the restaurant now shows on `/nearby`.
2. Rider: Go online (allow location). Restaurant: Dispatch -> Find riders. The list says "real driving time (Google)" instead of "estimated travel time".
3. If something fails: Supabase Dashboard -> Edge Functions -> `geo` -> Logs. `503 not configured` = the secret is missing; `REQUEST_DENIED` = the API is not enabled or the key restriction excludes it.

## Privacy and security notes
- Customers never see rider names, phones or positions on the near-me or dispatch screens. After pickup only the live tracking map shows the rider's point (existing Phase 7 behaviour).
- Restaurants see a rider's first name, status and distance. Once a rider has ACCEPTED one of that restaurant's orders, the team also sees that rider's phone number on the dispatch and orders screens (tap to call). Riders who were only offered a job stay private. Rider location is shared only while Online; Going offline deletes it, and a rider silent for 15 minutes is set offline automatically.
- A customer's location is sent only as a request parameter and kept in the browser tab (sessionStorage); the server does not store it.
- Known limit: browsers pause pages in the background, so riders must keep the page open while online.
