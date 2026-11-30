-- Phase 8: order emails name their restaurant, and the "new order" mail goes only to that restaurant's team.
-- Run in the Supabase SQL editor; everything rolls back. FAILURES: 0 means pass.
do $$
declare
  r text[] := '{}'; oa uuid := gen_random_uuid(); ob uuid := gen_random_uuid(); c1 uuid := gen_random_uuid();
  ra bigint; rb bigint; o1 bigint; a bigint; n int; ea text; eb text;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as
    $f$ select case when coalesce(p_ok, false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, t.e, 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'Lastn')::jsonb
  from (values (oa, 'owner-a-' || left(oa::text, 6) || '@notify-check.dev', 'OwnA'),
               (ob, 'owner-b-' || left(ob::text, 6) || '@notify-check.dev', 'OwnB'),
               (c1, 'cust-' || left(c1::text, 6) || '@notify-check.dev', 'Cus1')) t(u, e, nm);
  select email into ea from auth.users where id = oa;
  select email into eb from auth.users where id = ob;
  update public.profiles set role = 'staff' where id in (oa, ob);
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, address, phone)
    values ('Mail A', 'mail-a', 'active', 200, oa, '5 A Road', '0801') returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Mail B', 'mail-b', 'active', 200, ob) returning id into rb;
  insert into public.restaurant_members values (ra, oa, 'owner'), (rb, ob, 'owner');
  insert into public.addresses (user_id, street_address, city, state) values (c1, '1 Test St', 'Lagos', 'Lagos') returning id into a;
  insert into public.orders (user_id, restaurant_id, address_id, subtotal, delivery_fee, discount, total_amount, delivery_street_address, delivery_city, delivery_state)
    values (c1, ra, a, 1000, 200, 0, 1200, '1 Test St', 'Lagos', 'Lagos') returning id into o1;
  insert into public.payments (order_id, payment_method, amount) values (o1, 'cash_on_delivery', 1200);   -- queues the emails

  r := r || pg_temp.m('the order payload names the restaurant',
         private.notif_payload(o1) ->> 'restaurant_name' = 'Mail A' and private.notif_payload(o1) ->> 'restaurant_slug' = 'mail-a');
  r := r || pg_temp.m('the payload carries the pickup address and phone',
         private.notif_payload(o1) ->> 'restaurant_address' = '5 A Road' and private.notif_payload(o1) ->> 'restaurant_phone' = '0801');
  select count(*) into n from private.notification_outbox where order_id = o1 and kind = 'order_received' and payload ->> 'restaurant_name' = 'Mail A';
  r := r || pg_temp.m('the customer email is queued with the restaurant name', n = 1);
  select count(*) into n from private.notification_outbox where order_id = o1 and kind = 'new_order' and to_email = ea and payload ->> 'restaurant_name' = 'Mail A';
  r := r || pg_temp.m('the owner of that restaurant gets the new-order email', n = 1);
  select count(*) into n from private.notification_outbox where order_id = o1 and kind = 'new_order' and to_email = eb;
  r := r || pg_temp.m('another restaurant''s owner gets nothing', n = 0);
  select count(*) into n from private.notification_outbox where order_id = o1 and kind = 'new_order' and to_email <> ea;
  r := r || pg_temp.m('no other staff or admin is emailed about it', n = 0);

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
