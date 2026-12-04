# FoodMarket Security & Quality Findings Report (owner's audit, 2 Dec 2026)

Source: owner-prepared static source-code review (not a penetration test) of repo LastDon-coder/Restaurant-Ordering-Delivery-System and the live deployment. It separates what was seen in code from what needs confirming in live Supabase/Vercel/Paystack settings. No secrets in the document. Overall conclusion: a reasonable security base; needs focused hardening and live-environment verification, not a rebuild.

## Findings (with the report's own assessment)
| # | Finding | Priority | Assessment |
|---|---|---|---|
| 3.1 | Edge Functions send `Access-Control-Allow-Origin: *` although an allowed-origin setting is read. Fix: explicit allowlist, echo only an approved Origin, add `Vary: Origin`, keep auth checks, test preflight. | P1 | Confirmed in code |
| 3.2 | Rate limits and request-body size limits not evident on sensitive functions (invitations, payments, search, password flows). Fix: per-IP and per-user limits, size limits, timeouts, 429 + logging. | P1 | Hardening gap |
| 3.3 | Production RLS, grants, exposed schemas, RPC functions and Storage policies not verified against the repo migrations. Fix: read-only production audit, compare with migrations, retest with separate customer/restaurant/rider/admin accounts. | P0 | Unverified |
| 3.4 | Auth lifecycle (sign-out, refresh expiry, password reset, email verification, deactivated accounts, role change during active session) not tested at runtime. | P1 | Runtime verification needed |
| 3.5 | Admin functions (admin_list_users, admin_set_role, admin_set_active) check for an active admin; confirm production grants allow only intended callers; test direct RPC as non-admin; audit role changes, deactivation, refunds. | P1 | Positive controls; grants to verify |
| 3.6 | Every Edge Function needs the same pattern: verify JWT, active status and role, ownership/tenant membership, schema validation, reject unexpected fields, safe errors; test missing/invalid tokens, wrong-tenant IDs, malformed JSON, oversized bodies, invalid state transitions. | P1 | Partial controls |
| 3.7 | No hardcoded secret in reviewed files, but no full Git-history scan or Vercel/Supabase variable review. Separate dev/staging/prod credentials; rotate anything exposed. | P0 | Unverified |
| 3.8 | Payments: amount from DB, ownership and NGN checks, HMAC-SHA512 webhook on the raw body are good. Needs idempotent webhook processing by provider reference, verify amount/currency/reference/status before marking paid, reconciliation of pending/failed/duplicate/refunded/mismatched transactions, alerts, Paystack test-mode end-to-end. | P0 | Positive controls; reconciliation to confirm |
| 3.9 | Uploads and Storage: no upload implementation or bucket policy found. Before enabling: public/private buckets, owner/restaurant-scoped access, validate size/extension/real MIME, random names, limit image dimensions, keep identity/financial docs private, retention rules. | P2 | Not assessed |
| 3.10 | No explicit security headers in Vercel config. Add HSTS, X-Content-Type-Options nosniff, X-Frame-Options DENY or CSP frame-ancestors, Referrer-Policy strict-origin-when-cross-origin, restrictive Permissions-Policy, and a CSP allowing Supabase, Paystack, maps and image origins (report-only first). | P1 | Recommendation |
| 4.1 | No CI (no GitHub Actions); no lint or unit-test script. Add CI: install, lint, build, SQL migration tests, Playwright smoke tests, dependency and secret scanning; require checks before merging to production. | P2 | Repository observation |
| 4.2 | README still describes the V1 single-restaurant model. Update for multi-restaurant architecture, roles, tenant boundaries, env var names (never values), migrations, Edge Functions, payment lifecycle, test commands, release checklist. | P2 | Repository observation |
| 4.3 | Release checklist items need an owner and evidence; mark complete only after a verified test or platform setting; rehearse with test accounts and payments. | P2 | Documented checks |

## Existing protections to keep
RLS on key tables; tenant policies and tests; roles from database profile data (not user-editable metadata); admin functions with active-admin checks and self-modification safeguards; server-side payment amounts with ownership and NGN checks; Paystack webhook signature on the raw body; frontend uses only the publishable key.

## Verification test plan (staging/test accounts, synthetic orders)
Customer isolation; restaurant isolation (menus, orders, payouts, bank details); role enforcement (customer/rider cannot call admin RPCs); deactivated account with an old session; order ownership (cannot pay another customer's order); payment amount tampering; webhook integrity (bad signature rejected, replay creates no duplicate); refund authorization and audit; CORS (unapproved origins get no permissive headers); rate limiting and oversized/malformed payloads; Storage private-file access; security headers and CSP not breaking checkout.

## Owner's safe next steps
1 Back up and know the restore procedure. 2 Audit production read-only (RLS status, policies, grants, functions, exposed schemas, Storage policies), export only sanitized results. 3 Code-level hardening in a branch. 4 Test in staging with separate role accounts and Paystack test mode. 5 Deploy carefully, smoke test, monitor logs. 6 Keep evidence (test results, migration versions, secret-rotation records, release approvals). Never share service-role keys, DB passwords, Paystack secret keys or tokens.

## Decision
Proceed with focused remediation and production verification before a broad public launch; repeat the review once P0 and P1 items have evidence.

## Remediation status (3 Dec 2026)
| # | Status | Evidence / what is left for the owner |
|---|---|---|
| 3.1 | Fixed + deployed | Origin allowlist with `Vary: Origin` in all browser-facing functions; `supabase/tests/edge_http_guard.test.ts` (15 cases). Owner: confirm a live preflight from the site and check the `ALLOWED_ORIGIN` secret value. |
| 3.2 | Fixed + deployed | 16 KB body cap (413), per-IP and per-user limits via `geo_hit` (fail closed), unknown fields rejected. Owner: watch function logs for 429/503. |
| 3.3 | Verified on live DB | Grants/RLS/exposed functions checked against migrations; tracking 39/39, realtime 18/18. No Storage buckets exist (see `STORAGE_GUIDE.md`). Owner: re-run older SQL test files once. |
| 3.4 | Verified on live DB | `auth_lifecycle.test.sql` 33/33: deactivation and role changes take effect immediately with an old token. Owner: manual check of sign-out, reset email and leaked-password protection in the dashboard. |
| 3.5 | Verified on live DB | All `admin_*` functions guarded; anon has no execute; non-admins refused; admin cannot demote or deactivate self. |
| 3.6 | Fixed + deployed | Same guard pattern in every Edge Function; webhook size cap added. |
| 3.7 | Partly done | Working tree and CI secret scan clean. Owner: rotate nothing found; review Vercel/Supabase variables and separate dev/prod keys. |
| 3.8 | Fixed + tested | `payment_hardening.test.sql` 14/14 (idempotent webhook, amount/currency checks). Owner: Paystack sandbox walk-through. Reconciliation built: `admin_payment_reconciliation(days)` (admin only, read-only; flags amount mismatch, paid-but-closed, stale pending, repeated attempts), tested 8/8. No screen for it yet; call it from the admin dashboard when you want one. |
| 3.9 | Guide written | `docs/STORAGE_GUIDE.md`; nothing to enforce until uploads exist. |
| 3.10 | In place, report-only | Headers in `frontend/vercel.json`; CSP is Report-Only. Owner: browse checkout and maps, check the console for violations, then enforce. |
| 4.1 | Done | `.github/workflows/ci.yml` (build, deno check, guard tests, secret scan, audit). No lint script exists yet; DB and e2e tests stay manual. |
| 4.2 | Done | README updated for V2. |
| 4.3 | Done | Sign-off table with owner and evidence columns in `docs/RELEASE_CHECKLIST.md`. |
