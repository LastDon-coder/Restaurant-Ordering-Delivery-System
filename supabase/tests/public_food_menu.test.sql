-- Public food menu (part 1): food from every active restaurant, searchable by category, never showing who sells it.
-- Run the whole file; everything rolls back; "FAILURES: 0" means all good.
do $$
declare
  r text[] := '{}'; oa uuid := gen_random_uuid(); ob uuid := gen_random_uuid(); oc uuid := gen_random_uuid();
  ra bigint; rb bigint; rc bigint; ca bigint; cb bigint; cc bigint; cd bigint; j jsonb; k jsonb; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as $f$ select case when coalesce(p_ok,false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated')::text, true); execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_anon() returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims','',true); execute 'reset role'; execute 'set local role anon'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  create function pg_temp.expect(p_name text, p_sql text, p_state text) returns text language plpgsql as $f$ begin execute p_sql; return pg_temp.m(p_name||' [expected '||p_state||', got ok]', p_state='ok'); exception when others then return pg_temp.m(p_name||' [expected '||p_state||', got '||sqlstate||']', sqlstate=p_state); end $f$;

  insert into auth.users (id,email,aud,role,raw_user_meta_data)
  select t.u,'x-'||left(t.u::text,8)||'@notify-check.dev','authenticated','authenticated',json_build_object('first_name',t.nm,'last_name','T')::jsonb
  from (values (oa,'OwnA'),(ob,'OwnB'),(oc,'OwnC')) t(u,nm);
  update public.profiles set role='staff' where id in (oa,ob,oc);
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by,lat,lng,phone,address) values ('Zebra Grill Secret','pm-alpha','active',200,oa,4.8156,7.0498,'08099990001','1 Hidden Rd') returning id into ra;
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by,lat,lng) values ('Yak Kitchen Secret','pm-beta','active',200,ob,4.9,7.1) returning id into rb;
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by) values ('Suspended Secret','pm-gamma','suspended',200,oc) returning id into rc;
  insert into public.restaurant_members values (ra,oa,'owner'),(rb,ob,'owner'),(rc,oc,'owner');
  insert into public.categories (category_name,restaurant_id) values ('Zz-Rice',ra) returning id into ca;
  insert into public.categories (category_name,restaurant_id) values ('zz-rice ',rb) returning id into cb;
  insert into public.categories (category_name,restaurant_id) values ('Zz-Soup',rb) returning id into cd;
  insert into public.categories (category_name,restaurant_id) values ('Zz-Hidden',rc) returning id into cc;
  insert into public.food_items (category_id,food_name,price,restaurant_id) values (ca,'Jollof Alpha',500,ra),(cb,'Fried Rice Beta',700,rb),(cd,'Pepper Soup 100%',900,rb),(cc,'Suspended Dish',100,rc);
  insert into public.food_items (category_id,food_name,price,restaurant_id,is_available) values (ca,'Sold Out Dish',300,ra,false);

  perform pg_temp.as_anon();
  j := public.list_public_foods(null, null, null, null, null, 'newest', 60, 0);
  r := r || pg_temp.m('anonymous can browse the public menu', jsonb_array_length(j->'items') >= 3);
  r := r || pg_temp.m('foods from BOTH active restaurants appear', exists (select 1 from jsonb_array_elements(j->'items') e where e->>'food_name'='Jollof Alpha') and exists (select 1 from jsonb_array_elements(j->'items') e where e->>'food_name'='Fried Rice Beta'));
  r := r || pg_temp.m('sold-out food and suspended restaurants are hidden', not exists (select 1 from jsonb_array_elements(j->'items') e where e->>'food_name' in ('Sold Out Dish','Suspended Dish')));
  r := r || pg_temp.m('NO restaurant name, slug, phone, address or id anywhere in the answer', j::text !~* 'Secret|pm-alpha|pm-beta|08099990001|Hidden Rd');
  r := r || pg_temp.m('only the intended food fields are returned', (select array_agg(x order by x) from jsonb_object_keys((j->'items')->0) x) = array['category','description','distance_km','food_name','id','image_url','orderable','price']);
  k := public.list_public_categories();
  r := r || pg_temp.m('"Zz-Rice" and "zz-rice " from two restaurants are ONE category chip with 2 foods', (select count(*) from jsonb_array_elements(k) e where lower(btrim(e->>'name'))='zz-rice')=1 and (select (e->>'count')::int from jsonb_array_elements(k) e where lower(btrim(e->>'name'))='zz-rice')=2);
  r := r || pg_temp.m('a category of a suspended restaurant is not listed', not exists (select 1 from jsonb_array_elements(k) e where e->>'name'='Zz-Hidden'));
  r := r || pg_temp.m('category chips never carry a restaurant', k::text !~* 'Secret');

  j := public.list_public_foods(null, 'ZZ-RICE', null, null, null, 'newest', 60, 0);
  r := r || pg_temp.m('search by category ignores case and spaces and spans restaurants', jsonb_array_length(j->'items')=2);
  j := public.list_public_foods('soup 100', null, null, null, null, 'newest', 60, 0);
  r := r || pg_temp.m('text search finds food by name', jsonb_array_length(j->'items')=1 and j->'items'->0->>'food_name'='Pepper Soup 100%');
  j := public.list_public_foods('100%', null, null, null, null, 'newest', 60, 0);
  r := r || pg_temp.m('a % in the search is literal text, not a wildcard', jsonb_array_length(j->'items')=1);
  j := public.list_public_foods('%', null, null, null, null, 'newest', 60, 0);
  r := r || pg_temp.m('searching just "%" matches only food containing a percent sign', jsonb_array_length(j->'items')=1);
  j := public.list_public_foods('zz-', null, null, null, null, 'price_desc', 60, 0);
  r := r || pg_temp.m('price sort high to low', (select array_agg((e->>'price')::numeric order by ord) from jsonb_array_elements(j->'items') with ordinality t(e,ord)) = array[900,700,500]::numeric[]);
  j := public.list_public_foods(null, null, null, null, null, 'newest', 1, 0);
  r := r || pg_temp.m('paging: limit 1 says there is more', jsonb_array_length(j->'items')=1 and (j->>'has_more')::boolean);
  j := public.list_public_foods('zz-', null, null, null, null, 'newest', 2, 2);
  r := r || pg_temp.m('paging: the last page has no more', (j->>'has_more')::boolean = false);

  -- distance: only with a location, rounded to 0.5 km, restaurants without a pin never match a radius
  j := public.list_public_foods(null, 'zz-soup', 4.8156, 7.0498, null, 'nearest', 10, 0);
  r := r || pg_temp.m('distance is rounded to the nearest half kilometre', (j->'items'->0->>'distance_km')::numeric * 2 = round((j->'items'->0->>'distance_km')::numeric * 2));
  j := public.list_public_foods(null, null, 4.8156, 7.0498, 2, 'nearest', 10, 0);
  r := r || pg_temp.m('radius 2 km keeps only the close restaurant', exists (select 1 from jsonb_array_elements(j->'items') e where e->>'food_name'='Jollof Alpha') and not exists (select 1 from jsonb_array_elements(j->'items') e where e->>'food_name'='Fried Rice Beta'));
  r := r || pg_temp.m('without a location there is no distance', (public.list_public_foods(null,null,null,null,null,'newest',5,0)->'items'->0->>'distance_km') is null);

  -- bad input
  r := r || pg_temp.expect('nearest needs a location', 'select public.list_public_foods(null,null,null,null,null,''nearest'',10,0)', '22023');
  r := r || pg_temp.expect('a radius needs a location', 'select public.list_public_foods(null,null,null,null,5,''newest'',10,0)', '22023');
  r := r || pg_temp.expect('latitude 95 is refused', 'select public.list_public_foods(null,null,95,7,null,''newest'',10,0)', '22023');
  r := r || pg_temp.expect('NaN location is refused', 'select public.list_public_foods(null,null,''NaN''::float8,7,null,''newest'',10,0)', '22023');
  r := r || pg_temp.expect('radius 500 km is refused', 'select public.list_public_foods(null,null,4.8,7,500,''newest'',10,0)', '22023');
  r := r || pg_temp.expect('unknown sort is refused', 'select public.list_public_foods(null,null,null,null,null,''random'',10,0)', '22023');
  r := r || pg_temp.expect('limit 1000 is refused', 'select public.list_public_foods(null,null,null,null,null,''newest'',1000,0)', '22023');
  r := r || pg_temp.expect('a 200-character search is refused', format('select public.list_public_foods(%L,null,null,null,null,''newest'',10,0)', repeat('a',200)), '22023');
  r := r || pg_temp.expect('a SQL-looking search is just text', 'select public.list_public_foods(''x''''; drop table food_items; --'',null,null,null,null,''newest'',10,0)', 'ok');

  -- the old direct reads still work for the public (policies now use the helper)
  select count(*) into n from public.food_items where restaurant_id in (ra, rb);
  r := r || pg_temp.m('anonymous can still read available food directly', n = 3);
  select count(*) into n from public.categories where restaurant_id = rc;
  r := r || pg_temp.m('...but not a suspended restaurant''s categories', n = 0);
  perform pg_temp.as_user(oa);
  select count(*) into n from public.food_items where restaurant_id = ra;
  r := r || pg_temp.m('a restaurant''s own team still sees ALL its food, sold out included', n = 2);

  perform pg_temp.as_su();
  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r,1), array_to_string(r, E'\n');
end $$;
