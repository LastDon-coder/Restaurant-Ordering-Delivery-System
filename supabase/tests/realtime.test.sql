-- Tests for version 2, Phase 6: realtime order status. Supabase Realtime only sends a subscriber the rows their Row Level
-- Security lets them SELECT, so this checks (1) which tables are published and (2) who can see which order/delivery rows.
-- Run the WHOLE file; everything is rolled back and the error at the bottom is the report ("FAILURES: 0" = all good).
do $$
declare
  r text[] := '{}';
  ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid(); ob uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid(); rd uuid := gen_random_uuid(); rd2 uuid := gen_random_uuid();
  ra bigint; rb bigint; o1 bigint; o2 bigint; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as
    $f$ select case when coalesce(p_ok, false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
         execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_anon() returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', '', true); execute 'reset role'; execute 'set local role anon'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  create function pg_temp.expect(p_name text, p_sql text, p_state text) returns text language plpgsql as
    $f$ begin execute p_sql; return pg_temp.m(p_name || ' [expected ' || p_state || ', got ok]', p_state = 'ok');
        exception when others then return pg_temp.m(p_name || ' [expected ' || p_state || ', got ' || sqlstate || ']', sqlstate = p_state); end $f$;
  create function pg_temp.mk(p_user uuid, p_rest bigint) returns bigint language plpgsql as $f$
  declare a bigint; o bigint;
  begin
    insert into public.addresses (user_id, street_address, city, state) values (p_user, '1 Test St', 'Lagos', 'Lagos') returning id into a;
    insert into public.orders (user_id, restaurant_id, address_id, subtotal, delivery_fee, discount, total_amount,
                               delivery_street_address, delivery_city, delivery_state)
    values (p_user, p_rest, a, 1000, 200, 0, 1200, '1 Test St', 'Lagos', 'Lagos') returning id into o;
    insert into public.payments (order_id, payment_method, amount) values (o, 'cash_on_delivery', 1200);
    return o;
  end $f$;
  create function pg_temp.seen(p_order bigint) returns int language sql as $f$ select count(*)::int from public.orders where id = p_order $f$;
  create function pg_temp.seen_d(p_order bigint) returns int language sql as $f$ select count(*)::int from public.deliveries where order_id = p_order $f$;

  ---------- what is published ----------
  select count(*) into n from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public';
  r := r || pg_temp.m('orders and deliveries are published to Realtime',
    exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'orders')
    and exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'deliveries'));
  r := r || pg_temp.m('delivery_locations and delivery_offers are published (live map + rider offers)',
    (select count(*) from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename in ('delivery_locations', 'delivery_offers')) = 2);
  r := r || pg_temp.m('rider_presence is NOT published (rider positions must not be broadcast)',
    not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'rider_presence'));
  r := r || pg_temp.m('no money or secret table is published (payments, ledger, payouts, settlement, refund requests, ...)',
    not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public'
                and tablename in ('payments', 'payment_attempts', 'payment_refunds', 'order_ledger', 'payouts', 'restaurant_settlement', 'refund_requests', 'profiles', 'restaurant_members')));

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'T')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(ob,'OwnB'),(c1,'Cus1'),(c2,'Cus2'),(rd,'Rider1'),(rd2,'Rider2')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa, ob);
  update public.profiles set role = 'rider' where id in (rd, rd2);
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Alpha', 'rt-alpha', 'active', 200, oa) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Beta', 'rt-beta', 'active', 200, ob) returning id into rb;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff'), (rb, ob, 'owner');
  o1 := pg_temp.mk(c1, ra);   -- customer 1's order at Alpha, delivered by rider 1
  o2 := pg_temp.mk(c2, rb);   -- customer 2's order at Beta, no rider
  insert into public.deliveries (order_id, rider_id) values (o1, rd);

  ---------- who would receive an event for each order (= who can SELECT the row) ----------
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('customer 1 receives their own order, not another customer''s', pg_temp.seen(o1) = 1 and pg_temp.seen(o2) = 0);
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('customer 2 does not receive customer 1''s order', pg_temp.seen(o1) = 0 and pg_temp.seen(o2) = 1);
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('Alpha staff receive Alpha''s order only', pg_temp.seen(o1) = 1 and pg_temp.seen(o2) = 0);
  perform pg_temp.as_user(ob);
  r := r || pg_temp.m('Beta''s owner receives Beta''s order only', pg_temp.seen(o2) = 1 and pg_temp.seen(o1) = 0);
  perform pg_temp.as_user(rd);
  r := r || pg_temp.m('rider 1 receives the order they deliver, not others', pg_temp.seen(o1) = 1 and pg_temp.seen(o2) = 0);
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.m('rider 2 (no job) receives no orders', pg_temp.seen(o1) = 0 and pg_temp.seen(o2) = 0);
  perform pg_temp.as_user(ad);
  r := r || pg_temp.m('the admin receives every order', pg_temp.seen(o1) = 1 and pg_temp.seen(o2) = 1);
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('an anonymous visitor cannot read orders at all', 'select count(*) from public.orders', '42501');
  r := r || pg_temp.expect('an anonymous visitor cannot read deliveries at all', 'select count(*) from public.deliveries', '42501');

  ---------- who would receive an event for each delivery ----------
  perform pg_temp.as_user(rd);
  r := r || pg_temp.m('rider 1 receives their own delivery', pg_temp.seen_d(o1) = 1);
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.m('rider 2 does not receive rider 1''s delivery', pg_temp.seen_d(o1) = 0);
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('Alpha staff receive the delivery of their order', pg_temp.seen_d(o1) = 1);
  perform pg_temp.as_user(ob);
  r := r || pg_temp.m('Beta''s owner does not receive Alpha''s delivery', pg_temp.seen_d(o1) = 0);
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('another customer does not receive it either', pg_temp.seen_d(o1) = 0);

  perform pg_temp.as_su();
  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
