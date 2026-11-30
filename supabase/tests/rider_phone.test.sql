-- Restaurant team members see the phone of the rider who ACCEPTED one of their orders, and nobody else's.
-- Run in the Supabase SQL editor; everything rolls back. FAILURES: 0 means pass.
do $$
declare
  r text[] := '{}'; oa uuid := gen_random_uuid(); ob uuid := gen_random_uuid(); c1 uuid := gen_random_uuid(); rd uuid := gen_random_uuid(); rd2 uuid := gen_random_uuid();
  ra bigint; rb bigint; o1 bigint; a bigint; b jsonb; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as
    $f$ select case when coalesce(p_ok, false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
         execute 'reset role'; execute 'set local role authenticated'; end $f$;
  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'Lastn')::jsonb
  from (values (oa,'OwnA'),(ob,'OwnB'),(c1,'Cus1'),(rd,'Rid1'),(rd2,'Rid2')) t(u, nm);
  update public.profiles set role = 'staff' where id in (oa, ob);
  update public.profiles set role = 'rider', phone = '08011112222' where id = rd;
  update public.profiles set role = 'rider', phone = '08033334444' where id = rd2;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Ph A', 'ph-a', 'active', 200, oa) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Ph B', 'ph-b', 'active', 200, ob) returning id into rb;
  insert into public.restaurant_members values (ra, oa, 'owner'), (rb, ob, 'owner');
  insert into public.addresses (user_id, street_address, city, state) values (c1, '1 Secret Test St', 'Lagos', 'Lagos') returning id into a;
  insert into public.orders (user_id, restaurant_id, address_id, subtotal, delivery_fee, discount, total_amount, delivery_street_address, delivery_city, delivery_state)
    values (c1, ra, a, 1000, 200, 0, 1200, '1 Secret Test St', 'Lagos', 'Lagos') returning id into o1;
  insert into public.payments (order_id, payment_method, amount) values (o1, 'cash_on_delivery', 1200);
  update public.orders set order_status = 'confirmed' where id = o1;
  update public.orders set order_status = 'preparing' where id = o1;
  update public.orders set order_status = 'ready_for_delivery' where id = o1;
  insert into public.deliveries (order_id, rider_id, delivery_status) values (o1, rd, 'assigned');

  perform pg_temp.as_user(oa);
  b := public.get_dispatch_board(ra);
  r := r || pg_temp.m('owner sees the accepted rider phone', b->0->>'rider_phone' = '08011112222');
  r := r || pg_temp.m('owner sees the rider first name', b->0->>'rider_first_name' = 'Rid1');
  r := r || pg_temp.m('board has no other rider phone', position('08033334444' in b::text) = 0);
  r := r || pg_temp.m('owner still cannot read the rider profile row', (select count(*) from public.profiles where id = rd) = 0);
  perform pg_temp.as_user(ob);
  begin perform public.get_dispatch_board(ra); r := r || pg_temp.m('other restaurant cannot read this board', false);
  exception when others then r := r || pg_temp.m('other restaurant cannot read this board', sqlstate = 'P0002'); end;
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('customer stage has no phone', position('0801' in public.get_order_stage(o1)::text) = 0);

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
