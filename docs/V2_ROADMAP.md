# Version 2 roadmap: multiple restaurants + live tracking

Status: Phases 1-5 are built and audited (2026-11-28); phases 6-9 remain. Money decisions (10% food + 10% delivery commission, admin-set; Paystack split payments; admin-recorded payouts) were confirmed by Andrew. Build order matters: each phase depends on the one before it.
We build one phase at a time, with a way to test it at the end of each (same as version 1).

## Goal

Turn the single-restaurant app into a platform where several restaurants each run their own menu, staff, orders and
delivery pricing, and where customers can watch an order and its rider move in real time.

Out of scope for v2 (decide later): mobile app, loyalty/promo codes, orders that mix several restaurants, identity/business
verification beyond admin approval, automated bank payouts.

## Design decisions (proposed defaults, change any of them before Phase 1)

1. **Tenancy model:** a new `restaurants` table; every restaurant-owned row carries `restaurant_id`. People are linked to
   restaurants through `restaurant_members (user_id, restaurant_id, member_role: owner | manager | staff)`.
2. **Roles:** `profiles.role` stays platform-level (`customer`, `rider`, `admin` = platform admin). The v1 `staff` role moves
   into `restaurant_members`, because one person's staff rights belong to one restaurant, not the whole platform.
3. **One restaurant per cart and per order.** Adding food from another restaurant asks to clear the cart first. A
   multi-restaurant checkout (split orders, split payments) is a separate, later feature.
4. **Delivery pricing is per restaurant:** base fee and delivery areas move from `private.settings` and `delivery_zones` to
   each restaurant.
5. **Riders are a platform-wide pool** that restaurants assign from (simple, and riders can serve several restaurants).
   Restaurant staff and managers assign a rider themselves. (Assumed, not yet confirmed: the alternative is riders per restaurant.)
6. **Money (assumed, not yet confirmed):** record each order's platform commission in a ledger first and pay restaurants out manually. Paystack split
   payments (subaccounts) need business verification for every restaurant, so they come last and only if wanted.
7. **URLs:** `/r/<slug>` for each restaurant (works with the current Vercel setup; subdomains can come later).
9. **Restaurant self-signup with admin approval (confirmed).** A signed-in user submits a restaurant application; the
   restaurant is created as `pending` and is invisible to customers. The platform admin receives an email, then approves
   or rejects it (with a reason) from an approval queue. Only approved restaurants can take orders. The applicant is
   emailed the decision. Abuse limits: verified email account, one pending application per user, field length limits.
8. **Existing data:** v1 data becomes "Restaurant #1" in a backfill migration, so nothing is lost and old orders keep working.

## Biggest risks (and how the plan deals with them)

- **Cross-restaurant data leaks** (staff of A reading orders of B). Every RLS policy and SQL function changes from "is staff"
  to "is a member of THIS restaurant". Phase 2 ends with a dedicated isolation test file that tries to break this.
- **Fake or spam restaurant signups.** Approval is manual, applications are rate-limited, and a pending restaurant can do
  nothing (no menu visible, no orders), so a bad application costs only an email to the admin.
- **Breaking live v1 orders during the migration.** Migrations are additive first (nullable `restaurant_id`, backfill, then
  `NOT NULL`), and the v1 SQL and e2e tests must stay green after every phase.
- **Web location limits.** A website can only share the rider's position while the rider's page is open and the screen is
  on; phones pause browsers in the background. Phase 7 is built for that (rider keeps the delivery screen open) and tells the
  rider when sharing stops. Reliable background tracking needs a native app (a later version).
- **Geocoding Nigerian street addresses is unreliable.** The customer can drop a pin on the map at checkout (optional)
  instead of relying on text-to-coordinates lookups.
- **Cost:** Supabase Realtime and map tiles have free limits. Phase 7 uses OpenStreetMap + Leaflet (no key) and throttles
  location updates.

## Phases

### Phase 1: Tenancy foundation (database only, no visible change) - DONE 2026-11-11
- `restaurants` (name, slug, description, logo, phone, address, is_open, status `pending | active | rejected | suspended`, review reason, base_delivery_fee, commission_percent).
- `restaurant_members`, helper functions `private.is_member(restaurant_id)` and `private.can_manage(restaurant_id)`.
- Add `restaurant_id` (temporary `DEFAULT 1` keeps v1 working until Phase 2) to `categories`, `food_items`, `delivery_zones`, `orders`, `carts`; create "Restaurant #1"; backfill; set `NOT NULL`.
- Move the v1 staff users into `restaurant_members` for Restaurant #1.
- Test: v1 SQL tests still pass; new tests for the helpers and the backfill.

### Phase 2: Security refactor + isolation tests - DONE 2026-11-25 (all 5 SQL test files pass; browser tests to re-run)
- Rewrite every policy and function (cart, `place_order`, status changes, rider assignment, reviews, refunds, zones, fees) to be restaurant-aware.
- Platform admin keeps global access; owner/manager/staff get their restaurant only.
- Added `add_restaurant_member` (staff cannot add anyone; manager adds staff; owner adds managers; admin appoints owners).
- New `tenancy.test.sql`: staff of A cannot read, change, approve, refund or assign anything of B (expect 42501 / P0002 everywhere).

### Phase 3: Customer side (DONE 2026-11-26; order emails carrying the restaurant name moved to Phase 8)
- Home page lists restaurants (open/closed, rating); `/r/<slug>` shows one menu; search by name.
- Cart rule: one restaurant per cart; clear-cart prompt when switching.
- Checkout and order pages show the restaurant; order emails and ratings carry it.

### Phase 4: Restaurant dashboards and onboarding (DONE 2026-11-26)
- Staff/manager pages scope to their restaurant; owners manage menu, hours/open switch, delivery fee and areas, team.
- Restaurant signup: a signed-in user applies (`submit_restaurant_application`); the owner membership exists but grants nothing until approval.
- Admin approval queue: approve or reject with a reason, suspend or reinstate; a new email kind `restaurant_pending` goes to
  every active admin when an application arrives (through the existing notification outbox), and the applicant is emailed the decision.
- Restaurant staff and managers assign riders from the platform pool.
- Per-restaurant reviews moderation (restaurant manager) with platform admin override.

### Phase 5: Money DONE (5a ledger, 5b report functions, 5c screens + CSV)
- Rules: two admin-set rates per restaurant (default 10% of the food and 10% of the delivery fee), the restaurant keeps the rest; online orders count when paid, cash orders when delivered; refunds reverse the row.
- `order_ledger` rows (gross, commission, restaurant share) created when an order is paid.
- Admin and owner reports: sales by day, by restaurant, commission owed; export to CSV.
- DONE: payouts (5d) and Paystack split payments (5e): admin connects a restaurant bank account; split orders are settled by Paystack, others through balances and payouts.

### Phase 6: Realtime status DONE
- Customer order page and order list, staff board and rider screen update instantly through Supabase Realtime (replaces the 20-30 second polling; a slow background refresh remains as a safety net, and it refreshes again when the connection returns or the tab becomes visible).
- Only `orders` and `deliveries` are published. RLS decides who receives which event (customer: own orders; restaurant team: their restaurant; rider: assigned jobs; admin: all; anonymous: nothing). Payments and every money table are deliberately NOT published (Realtime sends whole rows and ignores column grants).
- Events are only a "something changed" nudge: the screens re-read through their normal queries and never display the event payload. A small "Live / Reconnecting" badge shows the connection state.
- Tests: `realtime.test.sql` (publication + who can see which rows) and live-update checks in the browser lifecycle test.

### Phase 7: Live rider tracking DONE (without the optional drop-off pin and ETA)
- The rider taps **Share live location** on a job once the food is picked up (their own visible choice, with a "Sharing your location" indicator and a Stop button). The page sends one position about every 10 seconds, keeps the screen awake where the browser allows it, and stops at delivery.
- `delivery_locations` holds ONE latest point per delivery (no trail). `update_rider_location(order, lat, lng, accuracy)` checks the caller is the assigned rider, the order is out for delivery, validates the coordinates and ignores updates faster than every 3 seconds. The point is deleted when the delivery ends or the rider is changed, and anything older than 24 hours is purged hourly (pg_cron).
- Who can read it: the rider, the customer who placed the order, that restaurant's team and the platform admin (row-level security). It streams to open pages through Supabase Realtime.
- Customer order page shows a Leaflet + OpenStreetMap map with the rider marker, "updated N seconds ago" and a stale-signal warning; restaurant staff and the admin get a **Track rider** button on out-for-delivery orders.
- Not built (needs address geocoding): the customer's drop-off pin at checkout and a distance-based ETA. Browsers pause web pages in the background, so the rider must keep the page open while sharing.
- Tests: `tracking.test.sql` and a faked-location step in the browser lifecycle test.

### Phase 7b: Near-me page and rider dispatch DONE (Google Maps Platform)
- Customers: `/nearby` finds restaurants within a radius (default 5 km) from the browser location or a searched address; filters (cuisine, price, rating, delivery time), sort by distance or ETA, categories, photos, rating, open/closed and an estimated delivery time (prep time + straight-line travel). Restaurants without a map pin do not appear. Owners set the pin by address search (server geocodes).
- Restaurants: `/restaurant/dispatch` shows incoming orders and nearby available riders ranked by real driving time (Google Routes, estimate fallback). The restaurant asks one rider; if they do not accept within 3 minutes the next nearest available rider is asked automatically (pg_cron every 15 s). Stages: pending, assigned, accepted, picked up, delivered (or failed).
- Riders: Online / Break / Offline switch with live GPS only while online; job offers with a countdown. Riders appear to restaurants as first name + status + distance only; the profiles policy no longer lets restaurants read rider phone numbers.
- Setup and keys: `docs/GOOGLE_MAPS_SETUP.md`. Tests: `nearby.test.sql`, `dispatch.test.sql`, `rider_privacy.test.sql`.

### Phase 8: Notifications, SEO, polish DONE
- **Emails per restaurant:** order emails now carry the restaurant (name, slug, address, phone). The sender name, subject and heading are that restaurant's ("Mama Put <orders@yourdomain>"), the rider email gives the pickup restaurant and address, and links go to the right dashboard. Staff "new order" emails already went only to that restaurant's team (Phase 2); `email_context.test.sql` proves it. Applications and decisions keep the platform name. Mail queued before this change falls back to the platform name. The sender's address stays the one verified `MAIL_FROM` (Resend only sends from a verified domain), only the display name changes.
- **SEO:** each restaurant page sets its own title ("Name: order online | Restaurant"), description, Open Graph / Twitter tags and schema.org `Restaurant` data (`usePageMeta`). Canonical links were already per page. Login-only and team pages are `noindex` (robots.txt only stops crawling).
- **Sitemap:** `/sitemap.xml` is built on demand by `frontend/api/sitemap.js` from the public list of active restaurants (cached an hour), so approving or suspending a restaurant updates it with no code change. The static `sitemap.xml` was removed.
- Known limit: search engines that do not run JavaScript only see the default title. Pre-rendering is a later option if SEO becomes important.

### Phase 9: Tests and release (in progress: code side DONE, your go-live steps remain)
- **Independent security review** of the Google + dispatch code. Fixed (migration `20261201110001_dispatch_security_fixes.sql` and the `geo` function):
  - exact rider positions are shown to restaurants only for AVAILABLE riders (busy / on-delivery riders were trackable by moving a restaurant pin);
  - a restaurant pin can be changed 5 times a day;
  - address-search limits use the platform's real client IP (not a spoofable header), with a daily cap per person so one client cannot use up everyone's budget;
  - Accept and Cancel no longer deadlock (the order is locked before the offer);
  - going offline or on a break hands a waiting offer to the next rider at once;
  - a rider's phone is shown only if they ACCEPTED an offer for that order;
  - raw database error text is no longer returned to the browser.
- Release checklist: `docs/RELEASE_CHECKLIST.md`.
- Still yours: run the older SQL files and `npm run e2e` once more, the Paystack sandbox walk-through, and the settings in the checklist.

## Permission matrix (target)

| Action | Customer | Rider | Restaurant staff | Manager/Owner | Platform admin |
|---|---|---|---|---|---|
| Browse restaurants and menus | yes | yes | yes | yes | yes |
| Place an order | yes | no | no | no | no |
| See own orders | yes | assigned only | own restaurant | own restaurant | all |
| Confirm, prepare, reject, cancel orders | no | no | own restaurant | own restaurant | all |
| Assign a rider | no | no | own restaurant | own restaurant | all |
| Update delivery status and share location | no | assigned only | no | no | no |
| Edit menu, fees, areas | no | no | no | own restaurant | all |
| Moderate reviews | no | no | no | own restaurant | all |
| Refunds | no | no | no | request | approve |
| Apply to open a restaurant | yes | no | no | no | n/a |
| Approve, reject or suspend restaurants; manage platform users | no | no | no | no | yes |

## Questions to settle before Phase 1

Settled: restaurants sign up themselves and the admin approves them (admin is emailed); restaurants assign riders.
Still assumed (tell me if wrong): shared rider pool; manual payouts with a commission ledger (Paystack split payments
later); no drop-off map pin at checkout in v2 (text address plus the rider's live position only).

### Audit of phases 6-9 (Dec 2026)
Fixed: delivery_locations no longer stores rider_id (customers can read these rows); a rider's point is deleted when the ORDER leaves out_for_delivery; sitemap lists all active restaurants via `list_restaurant_slugs()`; not-found restaurant pages are `noindex`; realtime/tracking tests extended.
