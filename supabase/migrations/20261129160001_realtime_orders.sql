-- Phase 6: realtime order status.
-- WHY these two tables only: Supabase Realtime streams row changes to a browser, and for each subscriber it applies that
-- table's Row Level Security, so a customer only receives their own orders, restaurant staff only their restaurant's, and
-- a rider only their assigned jobs (the existing orders_select / deliveries_select policies). Anonymous visitors have no
-- SELECT on either table, so they receive nothing.
-- NOT published on purpose: payments (it holds Paystack references and split terms; Realtime sends whole rows and ignores
-- column-level grants), refund_requests, order_ledger, payouts and every other money table.
-- The browser treats each event as a "something changed" nudge and re-reads through the normal queries, so it never
-- trusts or displays the event payload itself.
alter publication supabase_realtime add table public.orders, public.deliveries;
