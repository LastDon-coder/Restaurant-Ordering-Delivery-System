-- Hide restaurant names (part 2): only a restaurant's own team and the admin can read its name.
-- Run the whole file AFTER migration 20261228100001; everything rolls back; "FAILURES: 0" means all good.
do $$
declare
  r text[] := '{}'; oa uuid := gen_random_uuid(); ob uuid := gen_random_uuid(); cu uuid := gen_random_uuid(); ad uuid := gen_random_uuid();
  ra bigint; rb bigint; ca bigint; fa bigint; j jsonb; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as $f$ select case when coalesce(p_ok,false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated')::text, true); execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_anon() returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims','',true); execute 'reset role'; execute 'set local role anon'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  create function pg_temp.expect(p_name text, p_sql text, p_state text) returns text language plpgsql as $f$ begin execute p_sql; return pg_temp.m(p_name||' [expected '||p_state||', got ok]', p_state='ok'); exception when others then return pg_temp.m(p_name||' [expected '||p_state||', got '||sqlstate||']', sqlstate=p_state); end $f$;

  insert into auth.users (id,email,aud,role,raw_user_meta_data)
  select t.u,'x-'||left(t.u::text,8)||'@notify-check.dev','authenticated','authenticated',json_build_object('first_name',t.nm,'last_name','T')::jsonb
  from (values (oa,'OwnA'),(ob,'OwnB'),(cu,'Cust'),(ad,'Adm')) t(u,nm);
  update public.profiles set role='staff' where id in (oa,ob);
  update public.profiles set role='admin' where id = ad;
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by,phone,address) values ('Zebra Grill Secret','pp-alpha','active',200,oa,'08099990001','1 Hidden Rd') returning id into ra;
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by) values ('Yak Kitchen Secret','pp-beta','active',200,ob) returning id into rb;
  insert into public.restaurant_members values (ra,oa,'owner'),(rb,ob,'owner');
  insert into public.categories (category_name,restaurant_id) values ('Pp-Rice',ra) returning id into ca;
  insert into public.food_items (category_id,food_name,price,restaurant_id) values (ca,'Pp Jollof',500,ra) returning id into fa;

  -- the public cannot read restaurant rows
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot select from restaurants', 'select name from public.restaurants', '42501');
  r := r || pg_temp.expect('anonymous cannot call list_restaurants', 'select public.list_restaurants(null)', '42501');
  r := r || pg_temp.expect('anonymous cannot call get_restaurant', $q$select public.get_restaurant('pp-alpha')$q$, '42501');
  r := r || pg_temp.expect('anonymous cannot call list_restaurant_slugs', 'select public.list_restaurant_slugs()', '42501');

  -- but the food, categories and public menu still work
  select count(*) into n from public.food_items where food_name = 'Pp Jollof';
  r := r || pg_temp.m('anonymous can still read food directly', n = 1);
  j := public.list_public_foods(null, 'pp-rice', null, null, null, 'newest', 10, 0);
  r := r || pg_temp.m('public menu still lists the food', jsonb_array_length(j->'items') = 1);
  r := r || pg_temp.m('public menu still shows no restaurant identity', j::text !~* 'Secret|pp-alpha|08099990001|Hidden Rd');

  -- a customer
  perform pg_temp.as_user(cu);
  select count(*) into n from public.restaurants;
  r := r || pg_temp.m('a customer sees no restaurant rows', n = 0);
  r := r || pg_temp.expect('a customer cannot call list_restaurants', 'select public.list_restaurants(null)', '42501');
  r := r || pg_temp.expect('a customer cannot call list_nearby_restaurants', 'select public.list_nearby_restaurants(4.8, 7.0, 5, null, null, null, null, ''distance'')', '42501');
  r := r || pg_temp.expect('a customer can still add food to the cart', format('select public.add_to_cart(%s, 2)', fa), 'ok');
  r := r || pg_temp.expect('adding the same food again adds to the quantity', format('select public.add_to_cart(%s, 1)', fa), 'ok');
  j := public.get_cart(ra);
  r := r || pg_temp.m('the cart still works (items and totals)', jsonb_array_length(j->'items') = 1 and (j->'summary'->>'subtotal')::numeric = 1500);
  r := r || pg_temp.m('the cart carries the restaurant id and open state', (j->'restaurant'->>'id')::bigint = ra and (j->'restaurant'->>'is_open') is not null);
  r := r || pg_temp.m('the cart carries NO restaurant name or slug', not (j->'restaurant' ? 'name') and not (j->'restaurant' ? 'slug') and j::text !~* 'Secret|pp-alpha');
  j := public.get_carts();
  r := r || pg_temp.m('get_carts carries no restaurant name either', j::text !~* 'Secret|pp-alpha');

  r := r || pg_temp.expect('a customer can still read delivery zones', 'select count(*) from public.delivery_zones', 'ok');

  -- riders: the functions no longer read the name or the phone
  perform pg_temp.as_su();
  r := r || pg_temp.m('get_my_deliveries no longer reads the restaurant name or phone', pg_get_functiondef('public.get_my_deliveries()'::regprocedure) !~* 'r\.name|r\.phone');
  r := r || pg_temp.m('get_my_offers no longer reads the restaurant name', pg_get_functiondef('public.get_my_offers()'::regprocedure) !~* 'r\.name');

  -- a restaurant's own team still sees ITS name, and only its own
  perform pg_temp.as_user(oa);
  select count(*) into n from public.restaurants where name = 'Zebra Grill Secret';
  r := r || pg_temp.m('the owner still reads their own restaurant', n = 1);
  select count(*) into n from public.restaurants where id = rb;
  r := r || pg_temp.m('the owner cannot read another restaurant', n = 0);
  perform pg_temp.as_user(ob);
  select count(*) into n from public.restaurants where id = ra;
  r := r || pg_temp.m('another restaurant cannot read this one either', n = 0);

  -- the platform admin still sees all names
  perform pg_temp.as_user(ad);
  select count(*) into n from public.restaurants where id in (ra, rb);
  r := r || pg_temp.m('the admin still reads every restaurant', n = 2);

  perform pg_temp.as_su();
  raise exception E'TEST REPORT\nFAILURES: %\n%', (select count(*) from unnest(r) x where x like 'FAIL%'), array_to_string(r, E'\n');
end $$;
