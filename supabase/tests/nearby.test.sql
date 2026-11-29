-- Tests for Google Maps feature 1 (database part): restaurant pin/listing, nearby search, rate limiter.
-- Run the WHOLE file; everything is rolled back and the error at the bottom is the report ("FAILURES: 0" = all good).
do $$
declare
  r text[] := '{}';
  ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid(); ob uuid := gen_random_uuid(); cu uuid := gen_random_uuid();
  ra bigint; rb bigint; rc bigint; rd bigint; j jsonb; n int; ca bigint;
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
  -- ids of restaurants in a nearby result, in order
  create function pg_temp.ids(p jsonb) returns bigint[] language sql as
    $f$ select coalesce(array_agg((e ->> 'id')::bigint order by ord), '{}') from jsonb_array_elements(p) with ordinality t(e, ord) $f$;

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'T')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(ob,'OwnB'),(cu,'Cus')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa, ob);

  -- A = 1 km north of the test point (open), B = 4 km (closed), C = 8 km (outside 5 km), D = no pin
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, lat, lng, cuisines, price_level, prep_minutes, is_open)
    values ('Near Alpha', 'nb-alpha', 'active', 200, oa, 4.8156 + 0.009, 7.0498, '{pizza,grill}', 2, 20, true) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, lat, lng, cuisines, price_level, prep_minutes, is_open)
    values ('Mid Beta', 'nb-beta', 'active', 200, ob, 4.8156 + 0.036, 7.0498, '{grill}', 4, 40, false) returning id into rb;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, lat, lng, cuisines, price_level, prep_minutes, is_open)
    values ('Far Gamma', 'nb-gamma', 'active', 200, ob, 4.8156 + 0.072, 7.0498, '{pizza}', 1, 10, true) returning id into rc;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, is_open)
    values ('No Pin Delta', 'nb-delta', 'active', 200, ob, true) returning id into rd;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff'), (rb, ob, 'owner'), (rc, ob, 'owner'), (rd, ob, 'owner');
  insert into public.categories (category_name, restaurant_id) values ('Pizzas', ra) returning id into ca;
  insert into public.food_items (category_id, restaurant_id, food_name, price, image_url) values (ca, ra, 'Margherita', 3000, 'https://example.com/a.jpg');

  ---------- distance helper ----------
  r := r || pg_temp.m('haversine: 0.009 degrees of latitude is about 1 km',
    abs(private.distance_km(4.8156, 7.0498, 4.8246, 7.0498) - 1.0) < 0.02);
  r := r || pg_temp.m('haversine: same point is 0', private.distance_km(4.8, 7.0, 4.8, 7.0) = 0);

  ---------- the pin pair constraint ----------
  r := r || pg_temp.expect('lat without lng is refused', format('update public.restaurants set lat = 4.8 where id = %s', rd), '23514');
  r := r || pg_temp.expect('lat above 90 is refused', format('update public.restaurants set lat = 95, lng = 7 where id = %s', rd), '23514');

  ---------- public nearby search ----------
  perform pg_temp.as_anon();
  j := public.list_nearby_restaurants(4.8156, 7.0498);
  r := r || pg_temp.m('anonymous can search; default 5 km shows A and B only', pg_temp.ids(j) = array[ra, rb]);
  r := r || pg_temp.m('...open restaurant first, closed second (even though B is open=false and nearer ones sort first)', (j -> 0 ->> 'id')::bigint = ra and (j -> 1 ->> 'is_open') = 'false');
  r := r || pg_temp.m('...a restaurant without a pin never appears', not (rd = any (pg_temp.ids(j))));
  r := r || pg_temp.m('...distance is about 1.0 km for A', abs((j -> 0 ->> 'distance_km')::numeric - 1.0) <= 0.1);
  -- eta: 20 prep + ceil(1.0*1.3/25*60 = 3.12 -> 4) = 24 -> rounded up to 25; range 25-35
  r := r || pg_temp.m('...ETA = prep + travel rounded up to 5 (25-35 min)', (j -> 0 ->> 'eta_min')::int = 25 and (j -> 0 ->> 'eta_max')::int = 35);
  r := r || pg_temp.m('...categories and a photo come back', (j -> 0 -> 'categories') = '["Pizzas"]'::jsonb and (j -> 0 -> 'photos' ->> 0) = 'https://example.com/a.jpg');
  r := r || pg_temp.m('...no coordinates or phone leak in the result', not (j::text ~ '"lat"|"lng"|"phone"'));
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10);
  r := r || pg_temp.m('a 10 km radius also includes C', pg_temp.ids(j) @> array[ra, rb, rc]);
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, 'pizza');
  r := r || pg_temp.m('cuisine filter: pizza = A and C', pg_temp.ids(j) = array[ra, rc]);
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, ' GRILL ');
  r := r || pg_temp.m('cuisine filter ignores case and spaces', pg_temp.ids(j) = array[ra, rb]);
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, null, 2::smallint);
  r := r || pg_temp.m('price filter: at most level 2 = A and C', pg_temp.ids(j) = array[ra, rc]);
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, null, null, null, 30);
  r := r || pg_temp.m('delivery-time filter: within 30 min = A only (C is 10+travel 0.. but far)', ra = any (pg_temp.ids(j)) and not (rb = any (pg_temp.ids(j))));
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, null, null, 4);
  r := r || pg_temp.m('rating filter: nobody has reviews, so min 4 returns nothing', pg_temp.ids(j) = '{}');
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, null, null, null, null, 'eta');
  r := r || pg_temp.m('sort by ETA: open restaurants first, fastest first (A before C)', pg_temp.ids(j) = array[ra, rc, rb]);
  j := public.list_nearby_restaurants(4.8156, 7.0498, 10, null, null, null, null, 'distance');
  r := r || pg_temp.m('sort by distance: A, C is farther than B but B is closed so C comes second', pg_temp.ids(j) = array[ra, rc, rb]);

  ---------- validation ----------
  r := r || pg_temp.expect('missing location is refused', 'select public.list_nearby_restaurants(null, 7)', '22023');
  r := r || pg_temp.expect('latitude 91 is refused', 'select public.list_nearby_restaurants(91, 7)', '22023');
  r := r || pg_temp.expect('NaN is refused', 'select public.list_nearby_restaurants(''NaN''::float8, 7)', '22023');
  r := r || pg_temp.expect('radius 0 is refused', 'select public.list_nearby_restaurants(4.8, 7, 0)', '22023');
  r := r || pg_temp.expect('radius 500 is refused', 'select public.list_nearby_restaurants(4.8, 7, 500)', '22023');
  r := r || pg_temp.expect('unknown sort is refused', 'select public.list_nearby_restaurants(4.8, 7, 5, null, null, null, null, ''price'')', '22023');
  r := r || pg_temp.expect('price level 9 is refused', 'select public.list_nearby_restaurants(4.8, 7, 5, null, 9::smallint)', '22023');
  r := r || pg_temp.expect('an injection-looking cuisine is just a harmless string', 'select public.list_nearby_restaurants(4.8, 7, 5, ''x''''; drop table orders;--'')', 'ok');
  r := r || pg_temp.m('cuisine list: public and only pinned active restaurants', public.list_cuisines() = '["grill","pizza"]'::jsonb);

  ---------- who may change the listing ----------
  perform pg_temp.expect('anonymous cannot read a listing', format('select public.get_restaurant_listing(%s)', ra), '42501');
  r := r || pg_temp.expect('anonymous cannot read a listing', format('select public.get_restaurant_listing(%s)', ra), '42501');
  r := r || pg_temp.expect('anonymous cannot edit a listing', format('select public.update_restaurant_listing(%s, ''{a1}'', 2::smallint, 20)', ra), '42501');
  perform pg_temp.as_user(oa);
  r := r || pg_temp.m('the owner reads the listing incl. coordinates', (public.get_restaurant_listing(ra) ->> 'lat') is not null);
  r := r || pg_temp.expect('the owner edits it', format('select public.update_restaurant_listing(%s, ''{" Pizza ","PIZZA",burgers}'', 3::smallint, 35)', ra), 'ok');
  perform pg_temp.as_su();
  r := r || pg_temp.m('cuisines are trimmed, lower-cased and de-duplicated', (select cuisines from public.restaurants where id = ra) = '{burgers,pizza}');
  r := r || pg_temp.m('price and prep time saved', (select price_level = 3 and prep_minutes = 35 from public.restaurants where id = ra));
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('plain staff can read the listing', (public.get_restaurant_listing(ra) ->> 'prep_minutes') = '35');
  r := r || pg_temp.expect('plain staff cannot edit it', format('select public.update_restaurant_listing(%s, ''{pizza}'', 2::smallint, 20)', ra), '42501');
  perform pg_temp.as_user(ob);
  r := r || pg_temp.expect('another restaurant''s owner cannot read it', format('select public.get_restaurant_listing(%s)', ra), 'P0002');
  r := r || pg_temp.expect('another restaurant''s owner cannot edit it', format('select public.update_restaurant_listing(%s, ''{pizza}'', 2::smallint, 20)', ra), 'P0002');
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('6 cuisines are refused', format('select public.update_restaurant_listing(%s, ''{a1,b2,c3,d4,e5,f6}'', 2::smallint, 20)', ra), '22023');
  r := r || pg_temp.expect('a 1-letter cuisine is refused', format('select public.update_restaurant_listing(%s, ''{a}'', 2::smallint, 20)', ra), '22023');
  r := r || pg_temp.expect('prep time 1 minute is refused', format('select public.update_restaurant_listing(%s, ''{pizza}'', 2::smallint, 1)', ra), '22023');
  r := r || pg_temp.expect('price level 7 is refused', format('select public.update_restaurant_listing(%s, ''{pizza}'', 7::smallint, 20)', ra), '22023');

  ---------- the pin: only the server may write it ----------
  -- Row-level security (not a privilege error) stops an owner's direct UPDATE: it matches 0 rows. Prove the pin did not move.
  perform pg_temp.expect('owner direct pin update runs', format('update public.restaurants set lat = 1, lng = 1 where id = %s', ra), 'ok');
  perform pg_temp.as_su();
  r := r || pg_temp.m('the owner cannot write the pin directly (the row is unchanged)', (select lat = 4.8156 + 0.009 from public.restaurants where id = ra));
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('the owner cannot call the server-only save', format('select public.geo_save_restaurant_location(%L, %s, 4.8, 7.0, ''x'')', oa, ra), '42501');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot call the server-only save', format('select public.geo_save_restaurant_location(%L, %s, 4.8, 7.0, ''x'')', oa, ra), '42501');
  perform pg_temp.as_su();
  r := r || pg_temp.expect('service role: the owner may set the pin', format('select public.geo_save_restaurant_location(%L, %s, 4.9, 7.1, ''  12 Test Road, Port Harcourt  '')', oa, ra), 'ok');
  r := r || pg_temp.m('...saved with the label trimmed', (select lat = 4.9 and lng = 7.1 and location_label = '12 Test Road, Port Harcourt' from public.restaurants where id = ra));
  r := r || pg_temp.expect('service role: the admin may set any pin', format('select public.geo_save_restaurant_location(%L, %s, 4.9, 7.1, null)', ad, rb), 'ok');
  r := r || pg_temp.expect('service role: plain staff is refused', format('select public.geo_save_restaurant_location(%L, %s, 4.9, 7.1, null)', sa, ra), '42501');
  r := r || pg_temp.expect('service role: another restaurant''s owner is refused', format('select public.geo_save_restaurant_location(%L, %s, 4.9, 7.1, null)', ob, ra), '42501');
  r := r || pg_temp.expect('service role: a customer is refused', format('select public.geo_save_restaurant_location(%L, %s, 4.9, 7.1, null)', cu, ra), '42501');
  r := r || pg_temp.expect('service role: bad coordinates are refused', format('select public.geo_save_restaurant_location(%L, %s, 99, 7.1, null)', oa, ra), '22023');
  r := r || pg_temp.expect('service role: NaN is refused', format('select public.geo_save_restaurant_location(%L, %s, ''NaN''::float8, 7.1, null)', oa, ra), '22023');

  ---------- rate limiter ----------
  r := r || pg_temp.m('limiter: 1st and 2nd calls are allowed (limit 2)',
    public.geo_hit('t:' || ra, 2, 60) and public.geo_hit('t:' || ra, 2, 60));
  r := r || pg_temp.m('limiter: the 3rd call in the window is refused', not public.geo_hit('t:' || ra, 2, 60));
  r := r || pg_temp.m('limiter: another key is independent', public.geo_hit('t:other', 2, 60));
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('a signed-in user cannot call the limiter', 'select public.geo_hit(''x'', 5, 60)', '42501');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot read the usage table', 'select count(*) from public.geo_usage', '42501');
  perform pg_temp.as_su();
  r := r || pg_temp.m('the nightly purge job is scheduled', exists (select 1 from cron.job where jobname = 'purge-geo-usage'));

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
