# Release checklist (version 2)

Tick each line before real customers use the platform. "You" = the project owner; items marked (code) are already done.

## 1. Tests (run after every migration)
- [ ] **Database tests:** paste each file from `supabase/tests/` into the Supabase SQL editor; every one must end with `FAILURES: 0`.
  Files: `auth_lifecycle`, `payment_hardening`, `payment_reconciliation`, `business_rules`, `reviews`, `notifications`, `tenancy_foundation`, `tenancy`, `restaurant_applications`, `restaurant_dashboard`,
  `ledger`, `reports`, `payouts`, `split`, `audit_fixes`, `realtime`, `tracking`, `nearby`, `dispatch`, `rider_privacy`, `rider_phone`, `email_context`.
  Last full results on the live project (re-run 4 Dec 2026 after the audit fixes): `auth_lifecycle` 33/33, `payment_reconciliation` 8/8, `tracking` 39/39, `realtime` 18/18, `dispatch` 101/101, `rider_privacy` 6/6, `rider_phone` 9/9, `email_context` 6/6, `nearby` 59/59 (the older files passed at their phase; re-run them once now).
- [ ] **Browser tests:** `cd frontend && npx playwright install chromium && npm run e2e`. First give the e2e restaurant a map pin (see README), otherwise the dispatch step fails.
- [ ] **Security advisors:** Supabase Dashboard -> Advisors. Expected leftovers are explained in the "Known and accepted" list below.

## 2. Supabase settings (you)
- [ ] Authentication -> Providers -> Email -> turn on **Leaked password protection**.
- [ ] Authentication -> URL Configuration: Site URL = your final domain; Redirect URLs include `/set-password` and `/reset-password` for it.
- [ ] Authentication -> SMTP: a custom sender (Supabase's built-in mail is rate-limited and meant for testing).
- [ ] Project Settings -> Database -> backups: confirm daily backups (Pro plan) or schedule your own dump before launch.
- [ ] Edge Function secrets present: `PAYSTACK_SECRET_KEY`, `ALLOWED_ORIGIN`, `RESEND_API_KEY`, `MAIL_FROM`, `RESTAURANT_NAME` (platform name), `SITE_URL`, `GOOGLE_MAPS_SERVER_KEY`.

## 3. Payments (you)
- [ ] Paystack **live** keys in the Supabase secret; webhook URL set to the `paystack-webhook` function; run one real small payment and one refund end to end.
- [ ] Walk the Paystack **sandbox** flow once first: online order, split payment, refund, admin payout.

## 4. Email (you)
- [ ] Resend: verify your sending domain (SPF + DKIM); set `MAIL_FROM` to an address on it. Order mail is sent as "<Restaurant> <that address>".
- [ ] Place one real order with a real address; check customer, restaurant staff and rider emails arrive and carry the restaurant name.

## 5. Google Maps (you) - see `docs/GOOGLE_MAPS_SETUP.md`
- [ ] Billing + budget alert, server key (Supabase secret), browser key (Vercel env, referrer-restricted).
- [ ] Each restaurant owner sets the map pin (Restaurant -> Settings). Without it the restaurant is not on the near-me page.
- [ ] Real-device check: a rider goes Online on a phone (keep the page open), staff "Find riders" -> "Ask", rider accepts.

## 6. Site (you)
- [ ] Custom domain on Vercel; set `VITE_SITE_URL`; update the Sitemap line in `frontend/public/robots.txt`.
- [ ] Open `/sitemap.xml` and confirm your active restaurants are listed.
- [ ] Vercel env has `VITE_SUPABASE_URL`, `VITE_SUPABASE_PUBLISHABLE_KEY` (and optionally `VITE_GOOGLE_MAPS_BROWSER_KEY`). No secret keys in any `VITE_` variable.

## 7. Go-live day
- [ ] Create the first real admin; change or remove the test accounts (`e2e-*@example.com`).
- [ ] Rollback plan: Vercel -> Deployments -> promote the previous deployment (frontend). Database changes are forward-only migrations; keep the pre-launch backup.

## Known and accepted
- **Advisor "SECURITY DEFINER functions executable by anon/authenticated":** intentional. Every function checks the caller's role inside; the anonymous ones are the public listing functions only (`list_restaurants`, `get_restaurant`, `list_nearby_restaurants`, `list_cuisines`, `get_food_ratings`, `list_food_reviews`).
- **`geo_usage` and `payment_attempts` have RLS with no policy:** intentional, only the server can touch them.
- **`pg_net` in the public schema:** installed by Supabase's extension setup; moving it can break the email trigger. Leave it.
- **Unused indexes / several permissive policies:** harmless at the current size; revisit when there is real traffic.
- **Riders must keep the page open** while Online (phones pause background web pages); the customer stage refreshes about every 15 s.
- **Direct "assign rider" (v1 behaviour)** still exists for staff and bypasses the ask/accept step; the rider's phone is then not shown (only accepted riders show it).

## Audit of phases 6-9 (Dec 2026)
- [ ] Database > Publications > `supabase_realtime` lists exactly: orders, deliveries, delivery_locations, delivery_offers (NOT rider_presence, payments or any money table).
- [ ] Run `supabase/tests/realtime.test.sql` and `tracking.test.sql` in the SQL Editor: both must end with `FAILURES: 0`.
- [ ] Open `/sitemap.xml` on the live site: it lists `/`, `/nearby` and one `/r/<slug>` per active restaurant (no 100 cap; uses `list_restaurant_slugs()`).

## 8. Sign-off (fill in before launch)
| Area | Owner | Evidence (link, screenshot or date) | Done |
|---|---|---|---|
| Database tests all `FAILURES: 0` | | | [ ] |
| Browser tests pass | | | [ ] |
| Supabase auth settings (leaked-password protection, SMTP, redirect URLs) | | | [ ] |
| Edge Function secrets verified (names only, never values) | | | [ ] |
| Paystack sandbox walk-through, then one live payment and refund | | | [ ] |
| Security headers verified live; CSP moved from Report-Only to enforced | | | [ ] |
| Backups confirmed and a restore tried once | | | [ ] |
| Real-device rider test | | | [ ] |
