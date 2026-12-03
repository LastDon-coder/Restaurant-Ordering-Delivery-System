-- Audit items 3.4 and 3.5 (auth lifecycle and admin functions).
-- Checks: who may call admin_* functions, that a deactivated account stops working at once even with an old session token,
-- that a role change takes effect immediately, and that an admin cannot lock themselves out.
-- Run the WHOLE file; everything is rolled back; "FAILURES: 0" at the bottom means all good.
do $$
declare
  r text[] := '{}';
  ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid(); ob uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid(); rd uuid := gen_random_uuid();
  ra bigint; rb bigint; cat bigint; f1 bigint; o bigint; n int; missing text;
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

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'T')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(ob,'OwnB'),(c1,'Cus1'),(c2,'Cus2'),(rd,'Rider1')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa, ob);
  update public.profiles set role = 'rider' where id = rd;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Alpha', 'au-alpha', 'active', 200, oa) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Beta', 'au-beta', 'active', 200, ob) returning id into rb;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff'), (rb, ob, 'owner');
  insert into public.categories (category_name, restaurant_id) values ('AU-Cat', ra) returning id into cat;
  insert into public.food_items (category_id, food_name, price, restaurant_id) values (cat, 'AU-Food', 500, ra) returning id into f1;

  ---------- every admin_* function is guarded ----------
  select string_agg(p.proname || '(' || pg_get_function_identity_arguments(p.oid) || ')', ', ') into missing
  from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
  where ns.nspname = 'public' and p.proname like 'admin\_%'
    and pg_get_functiondef(p.oid) not ilike '%private.is_admin()%'
    and pg_get_functiondef(p.oid) not ilike '%private.resolve_restaurant(%';   -- admin_set_delivery_fee: permission lives in resolve_restaurant
  r := r || pg_temp.m('every admin_* function checks is_admin() or resolve_restaurant() [unguarded: ' || coalesce(missing, 'none') || ']', missing is null);
  r := r || pg_temp.m('anonymous visitors have no execute right on any admin_* function', not exists (
    select 1 from pg_proc p join pg_namespace ns on ns.oid = p.pronamespace
    where ns.nspname = 'public' and p.proname like 'admin\_%' and has_function_privilege('anon', p.oid, 'execute')));

  ---------- non-admins are refused ----------
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous: admin_list_users', 'select public.admin_list_users(null)', '42501');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('customer: admin_list_users', 'select public.admin_list_users(null)', '42501');
  r := r || pg_temp.expect('customer: admin_set_role (cannot promote self)', format('select public.admin_set_role(%L, ''admin'')', c1), '42501');
  r := r || pg_temp.expect('customer: admin_set_active', format('select public.admin_set_active(%L, false)', c2), '42501');
  r := r || pg_temp.expect('customer: admin_list_settlements', 'select public.admin_list_settlements()', '42501');
  r := r || pg_temp.expect('customer: admin_list_refund_requests', 'select public.admin_list_refund_requests(null)', '42501');
  r := r || pg_temp.expect('customer: admin_set_commission', format('select public.admin_set_commission(%s, 1, 1)', ra), '42501');
  r := r || pg_temp.expect('customer: admin_set_delivery_fee for a restaurant', format('select public.admin_set_delivery_fee(%s, 100)', ra), '42501');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.expect('restaurant staff: admin_set_role', format('select public.admin_set_role(%L, ''admin'')', sa), '42501');
  r := r || pg_temp.expect('restaurant staff: admin_list_users', 'select public.admin_list_users(null)', '42501');
  r := r || pg_temp.expect('restaurant staff: admin_set_delivery_fee (staff are not managers)', format('select public.admin_set_delivery_fee(%s, 100)', ra), '42501');
  perform pg_temp.as_user(ob);
  r := r || pg_temp.expect('another restaurant''s owner: admin_set_delivery_fee on Alpha', format('select public.admin_set_delivery_fee(%s, 100)', ra), '42501');
  r := r || pg_temp.expect('an owner: admin_set_commission (platform money is admin only)', format('select public.admin_set_commission(%s, 1, 1)', rb), '42501');
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('rider: admin_set_role', format('select public.admin_set_role(%L, ''admin'')', rd), '42501');
  r := r || pg_temp.expect('rider: admin_set_active', format('select public.admin_set_active(%L, false)', c1), '42501');

  ---------- admin cannot lock themselves out ----------
  perform pg_temp.as_user(ad);
  r := r || pg_temp.expect('admin works: admin_list_users', 'select public.admin_list_users(null)', 'ok');
  r := r || pg_temp.expect('admin cannot change their own role', format('select public.admin_set_role(%L, ''customer'')', ad), '55000');
  r := r || pg_temp.expect('admin cannot deactivate themselves', format('select public.admin_set_active(%L, false)', ad), '55000');

  ---------- a role change applies at once (the role is read from the database, never from the token) ----------
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('before: c2 is a customer', private.user_role() = 'customer');
  perform pg_temp.as_user(ad);
  perform public.admin_set_role(c2, 'rider');
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('after the admin promotes them, the SAME session token is a rider', private.user_role() = 'rider');
  perform pg_temp.as_user(ad);
  perform public.admin_set_role(c2, 'customer');
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('...and demoting takes effect at once too', private.user_role() = 'customer');

  ---------- a deactivated account stops working at once, even with an old, still-valid token ----------
  perform pg_temp.as_user(c1);
  perform public.add_to_cart(f1, 1);
  o := public.place_order('{"street_address":"1 Test Rd","city":"PH","state":"Rivers"}'::jsonb, 'cash_on_delivery');
  perform pg_temp.as_user(ad);
  perform public.admin_set_active(c1, false);
  perform public.admin_set_active(sa, false);
  perform public.admin_set_active(rd, false);
  perform public.admin_set_active(oa, false);
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('deactivated customer cannot add to cart', format('select public.add_to_cart(%s, 1)', f1), '42501');
  r := r || pg_temp.expect('deactivated customer cannot place an order', 'select public.place_order(''{"street_address":"1 Test Rd","city":"PH","state":"Rivers"}''::jsonb, ''cash_on_delivery'')', '42501');
  r := r || pg_temp.expect('deactivated customer cannot read the cart', 'select public.get_cart()', '42501');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.expect('deactivated staff member cannot change an order status', format('select public.change_order_status(%s, ''confirmed'')', o), '42501');
  r := r || pg_temp.m('deactivated staff member no longer sees the restaurant''s orders', (select count(*) from public.orders where id = o) = 0);
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('deactivated owner cannot change the delivery fee', format('select public.admin_set_delivery_fee(%s, 100)', ra), '42501');
  perform pg_temp.as_user(rd);
  r := r || pg_temp.expect('deactivated rider cannot go online', 'select public.rider_set_status(''available'', 4.8, 7.0, 10)', '42501');
  r := r || pg_temp.expect('deactivated rider cannot list deliveries', 'select public.get_my_deliveries()', '42501');
  perform pg_temp.as_su();
  update public.profiles set role = 'admin' where id = ad;   -- admin (still active) deactivates ANOTHER admin below
  update public.profiles set role = 'admin' where id = oa;
  perform pg_temp.as_user(ad);
  perform public.admin_set_active(oa, false);
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('a deactivated ADMIN loses admin rights immediately', 'select public.admin_list_users(null)', '42501');
  perform pg_temp.as_user(ad);
  perform public.admin_set_active(oa, true);
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('reactivating restores access', 'select public.admin_list_users(null)', 'ok');

  perform pg_temp.as_su();
  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
