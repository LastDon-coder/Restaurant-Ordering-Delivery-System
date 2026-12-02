-- Tests for version 2, Phase 7: live rider tracking (who may report a location, validation, throttle, who may read it,
-- direct writes closed, cleanup when a delivery ends, 24-hour purge). Run the WHOLE file; everything is rolled back and the
-- error at the bottom is the report ("FAILURES: 0" = all good).
do $$
declare
  r text[] := '{}';
  ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid(); ob uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid(); rd uuid := gen_random_uuid(); rd2 uuid := gen_random_uuid();
  ra bigint; rb bigint; o1 bigint; o2 bigint; dl bigint; v boolean; n int; lat1 double precision;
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
  create function pg_temp.seen(p_order bigint) returns int language sql as $f$ select count(*)::int from public.delivery_locations where order_id = p_order $f$;

  r := r || pg_temp.m('delivery_locations is published to Realtime',
    exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'delivery_locations'));
  r := r || pg_temp.m('the hourly purge job is scheduled', exists (select 1 from cron.job where jobname = 'purge-rider-locations'));

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'T')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(ob,'OwnB'),(c1,'Cus1'),(c2,'Cus2'),(rd,'Rider1'),(rd2,'Rider2')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa, ob);
  update public.profiles set role = 'rider' where id in (rd, rd2);
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Alpha', 'tr-alpha', 'active', 200, oa) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Beta', 'tr-beta', 'active', 200, ob) returning id into rb;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff'), (rb, ob, 'owner');
  o1 := pg_temp.mk(c1, ra);
  o2 := pg_temp.mk(c2, rb);
  insert into public.deliveries (order_id, rider_id) values (o1, rd) returning id into dl;
  update public.orders set order_status = 'confirmed' where id = o1;
  update public.orders set order_status = 'preparing' where id = o1;
  update public.orders set order_status = 'ready_for_delivery' where id = o1;

  ---------- before pickup ----------
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('the rider cannot share a location before pickup', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), '55000');

  perform pg_temp.as_su();
  update public.orders set order_status = 'out_for_delivery' where id = o1;
  update public.deliveries set delivery_status = 'picked_up' where id = dl;

  ---------- who may report ----------
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.expect('another rider cannot report on this delivery', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), 'P0002');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('the customer cannot report a location', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), 'P0002');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.expect('restaurant staff cannot report a location', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), 'P0002');
  perform pg_temp.as_user(ad);
  r := r || pg_temp.expect('not even the admin can report a location', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), 'P0002');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot report a location', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), '42501');

  ---------- validation ----------
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('latitude above 90 is refused', format('select public.update_rider_location(%s, 91, 7.0, 10)', o1), '22023');
  r := r || pg_temp.expect('longitude below -180 is refused', format('select public.update_rider_location(%s, 4.8, -181, 10)', o1), '22023');
  r := r || pg_temp.expect('NaN is refused', format('select public.update_rider_location(%s, ''NaN''::float8, 7.0, 10)', o1), '22023');
  r := r || pg_temp.expect('a missing coordinate is refused', format('select public.update_rider_location(%s, null, 7.0, 10)', o1), '22023');
  r := r || pg_temp.expect('an unknown order is "not found"', 'select public.update_rider_location(999999999, 4.8, 7.0, 10)', 'P0002');

  ---------- the assigned rider reports ----------
  v := public.update_rider_location(o1, 4.8156, 7.0498, 12);
  r := r || pg_temp.m('the assigned rider can report while out for delivery', v);
  r := r || pg_temp.m('...and exactly one latest point is stored', pg_temp.seen(o1) = 1);
  v := public.update_rider_location(o1, 5.5, 7.5, 12);
  r := r || pg_temp.m('a second report within 3 seconds is ignored (throttle)', not v);
  perform pg_temp.as_su();
  select lat into lat1 from public.delivery_locations where order_id = o1;
  r := r || pg_temp.m('...and keeps the earlier point', lat1 = 4.8156);
  update public.delivery_locations set updated_at = now() - interval '10 seconds' where order_id = o1;
  perform pg_temp.as_user(rd);
  v := public.update_rider_location(o1, 4.82, 7.05, null);
  r := r || pg_temp.m('after 3+ seconds the point moves', v and (select lat from public.delivery_locations where order_id = o1) = 4.82);

  ---------- who can read it ----------
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('the customer sees their rider''s point', pg_temp.seen(o1) = 1);
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('another customer sees nothing', pg_temp.seen(o1) = 0);
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('the restaurant''s team sees it', pg_temp.seen(o1) = 1);
  perform pg_temp.as_user(ob);
  r := r || pg_temp.m('another restaurant''s team sees nothing', pg_temp.seen(o1) = 0);
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.m('another rider sees nothing', pg_temp.seen(o1) = 0);
  perform pg_temp.as_user(rd);
  r := r || pg_temp.m('the rider sees their own point', pg_temp.seen(o1) = 1);
  perform pg_temp.as_user(ad);
  r := r || pg_temp.m('the admin sees it', pg_temp.seen(o1) = 1);
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('an anonymous visitor cannot read locations', 'select count(*) from public.delivery_locations', '42501');

  ---------- no direct writes ----------
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('the rider cannot insert a row directly', format('insert into public.delivery_locations (delivery_id, order_id, lat, lng) values (%s, %s, 1, 1)', dl, o1), '42501');
  r := r || pg_temp.expect('the rider cannot edit a row directly', format('update public.delivery_locations set lat = 1 where order_id = %s', o1), '42501');
  r := r || pg_temp.expect('the rider cannot delete a row directly', format('delete from public.delivery_locations where order_id = %s', o1), '42501');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('the customer cannot edit a row directly', format('update public.delivery_locations set lat = 1 where order_id = %s', o1), '42501');

  ---------- reassigning the rider clears the point ----------
  perform pg_temp.as_su();
  update public.deliveries set rider_id = rd2 where id = dl;
  r := r || pg_temp.m('changing the rider deletes the old rider''s point', (select count(*) from public.delivery_locations where order_id = o1) = 0);
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('the previous rider can no longer report', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), 'P0002');
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.expect('the new rider can', format('select public.update_rider_location(%s, 4.9, 7.1, 10)', o1), 'ok');

  ---------- the point is deleted when the delivery ends ----------
  perform pg_temp.as_su();
  update public.deliveries set delivery_status = 'delivered' where id = dl;
  r := r || pg_temp.m('delivered: the point is deleted', (select count(*) from public.delivery_locations where order_id = o1) = 0);
  perform pg_temp.as_user(rd2);
  r := r || pg_temp.expect('after delivery no more reports are accepted', format('select public.update_rider_location(%s, 4.8, 7.0, 10)', o1), '55000');

  ---------- 24-hour purge ----------
  perform pg_temp.as_su();
  insert into public.delivery_locations (delivery_id, order_id, lat, lng, updated_at) values (dl, o1, 4.8, 7.0, now() - interval '25 hours');
  n := private.purge_old_locations();
  r := r || pg_temp.m('the purge removes points older than 24 hours', n >= 1 and (select count(*) from public.delivery_locations where order_id = o1) = 0);
  insert into public.delivery_locations (delivery_id, order_id, lat, lng) values (dl, o1, 4.8, 7.0);
  perform private.purge_old_locations();
  r := r || pg_temp.m('...and keeps a recent one', (select count(*) from public.delivery_locations where order_id = o1) = 1);

  ---------- audit additions (Dec 2026) ----------
  r := r || pg_temp.m('the location row carries no rider id (customers must not learn it)', not exists (
    select 1 from information_schema.columns where table_schema = 'public' and table_name = 'delivery_locations' and column_name = 'rider_id'));
  perform pg_temp.as_su();
  delete from public.delivery_locations where order_id = o1;
  insert into public.delivery_locations (delivery_id, order_id, lat, lng) values (dl, o1, 4.8, 7.0);
  update public.orders set order_status = 'cancelled' where id = o1;
  r := r || pg_temp.m('an order that leaves out-for-delivery (cancelled) deletes the point', (select count(*) from public.delivery_locations where order_id = o1) = 0);

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
