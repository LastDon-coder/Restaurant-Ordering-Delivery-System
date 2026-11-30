-- After 20261130130001: a restaurant's team cannot read riders' profiles (phone, last name); everyone who should still can.
do $$
declare
  r text[] := '{}'; ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); rd uuid := gen_random_uuid(); ra bigint; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as
    $f$ select case when coalesce(p_ok, false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
         execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'Secretlast')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(c1,'Cus1'),(rd,'Rid1')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa);
  update public.profiles set role = 'rider', phone = '08011112222' where id = rd;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Priv A', 'pv-alpha', 'active', 200, oa) returning id into ra;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff');

  perform pg_temp.as_user(oa);
  r := r || pg_temp.m('an owner cannot read a rider''s profile', (select count(*) from public.profiles where id = rd) = 0);
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('staff cannot read a rider''s profile', (select count(*) from public.profiles where id = rd) = 0);
  r := r || pg_temp.m('staff cannot list riders by role', (select count(*) from public.profiles where role = 'rider') = 0);
  perform pg_temp.as_user(oa);
  r := r || pg_temp.m('an owner still reads their team members', (select count(*) from public.profiles where id = sa) = 1);
  perform pg_temp.as_user(rd);
  r := r || pg_temp.m('a rider still reads their own profile', (select count(*) from public.profiles where id = rd) = 1);
  perform pg_temp.as_user(ad);
  r := r || pg_temp.m('the admin still reads rider profiles', (select count(*) from public.profiles where id = rd) = 1);

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
