# Database tests

`business_rules.test.sql` checks the rules that protect money and permissions, using the real database functions,
RLS policies and constraints (82 checks, including delivery zones): role safety, server-side cart totals, price snapshots, status transitions,
who may do what, delivery flow, Paystack payment and refund handling, and admin safeguards.

`reviews.test.sql` (45 checks) covers reviews and ratings: delivered orders only, one review per item, admin approval before
anything is public, privacy of order ratings, and that nobody can write the tables directly. It builds its own test data.

`notifications.test.sql` (38 checks) covers the order emails: who is queued for which event, no duplicates, nothing for
test addresses, locked-down queue access, and the sender's lease and retry rules. No real email is sent (it is rolled back).

`tenancy_foundation.test.sql` (44 checks) covers version 2 Phase 1: the Restaurant #1 backfill, restaurant and team constraints,
cross-restaurant foreign keys, the membership helper functions, who can see pending restaurants, and that v1 still works.

`tenancy.test.sql` (80 checks) covers version 2 Phase 2: two restaurants try to read or change each other's orders, menu, fees,
reviews, refunds, deliveries and team. Staff cannot add team members; managers add staff to their own restaurant only.

`restaurant_applications.test.sql` (38 checks) covers version 2 Phase 4a: who may apply, the pending restaurant that grants nothing,
admin-only decisions and their allowed transitions, the owner's account becoming a staff account on approval, and the emails queued.

`restaurant_dashboard.test.sql` (41 checks) covers version 2 Phase 4b: the restaurant's own team editing details, the open switch,
the delivery fee and the team (add by email, remove), and that nobody can do any of it for another restaurant.

`ledger.test.sql` (about 40 checks) covers version 2 Phase 5a: ledger rows written when an online order is paid or a cash order is delivered,
the money split, rate snapshots, reversal on refund, who can read the ledger, and that only an admin can set commission.

`reports.test.sql` (about 30 checks) covers version 2 Phase 5b: the money reports (totals, sales by day, by restaurant, who owes whom),
who may ask (admin: all; owner/manager: own restaurant; everyone else refused) and the date-range checks.

`payouts.test.sql` (about 40 checks) covers version 2 Phase 5d: only the admin records or voids payouts, the direction and size limits,
settling a balance to exactly 0, voiding, the payout history, and that nobody writes the table directly.

`split.test.sql` (about 40 checks) covers version 2 Phase 5e: connecting a bank account (server only), the split terms the database
gives Paystack, rates frozen at the moment a payment starts, how split orders are booked and kept out of the balance, the fallbacks,
and who can see the connection. (The Paystack calls themselves need Paystack TEST mode.)

`audit_fixes.test.sql` (34 checks) covers the Phase 1-5 audit fixes: commission rates and other private restaurant columns are not readable by the public or by owners directly, riders see the pickup restaurant, and manager-to-admin refund requests (who may ask, one open request per order, dismiss with a note, auto-close when the payment is refunded).

`realtime.test.sql` (16 checks) covers version 2 Phase 6: only `orders` and `deliveries` are published to Realtime (no money table), and exactly who can receive which order and delivery rows (customer, restaurant team, rider, admin, anonymous).

`tracking.test.sql` (37 checks) covers version 2 Phase 7: only the assigned rider can report a location (and only while out for delivery), coordinate validation, the 3-second throttle, who can read the point, no direct writes, deletion when a delivery ends or the rider changes, and the 24-hour purge.

`nearby.test.sql` (59 checks) covers the near-me page: pins and listing details (owner/manager only), no coordinates or phones in results, radius, filters, sorting, open-first ordering and the pin-saving permission.

`dispatch.test.sql` (101 checks) covers rider dispatch: online/offline presence, nearby riders (first name only), ranking, one open offer per order and rider, accept / decline / 3-minute expiry cascading to the next rider, auto-offline, and what restaurants, riders and customers may see.

`rider_privacy.test.sql` (6 checks) covers that restaurant owners and staff cannot read a rider's profile (phone, last name), while the rider, the admin and team management still work.

`rider_phone.test.sql` (9 checks) covers that a restaurant team sees the phone only of the rider who ACCEPTED an offer for its order (a direct assignment shows none; never other riders, never another restaurant's board), that busy riders are listed without coordinates, and that customers never receive any of it.

`email_context.test.sql` (6 checks) covers Phase 8: order emails carry the restaurant's name, address and phone, the customer mail is queued with it, and the new-order mail reaches only that restaurant's team.

**Run any file:** paste the whole file into the Supabase SQL editor and run it. Everything happens inside one transaction that
is rolled back at the end, so no data is kept. The SQL editor shows an "error" that starts with `TEST REPORT`: that
message is the report. `FAILURES: 0` means everything passed; any line starting with `FAIL` tells you what broke.

Run it again after every migration or change to a function, policy or grant.
