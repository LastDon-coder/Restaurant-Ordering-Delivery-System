-- Payment reconciliation report (audit 3.8): admin only; flags stale pending, amount mismatch, paid-but-closed; leaves healthy orders alone.
-- Run the whole file; everything rolls back; "FAILURES: 0" means all good (8 checks).
do $$
declare
  r text[] := '{}'; ad uuid := gen_random_uuid(); c1 uuid := gen_random_uuid();
  ra bigint; cat bigint; f1 bigint; o bigint; res jsonb; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as $f$ select case when coalesce(p_ok,false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims', json_build_object('sub',u,'role','authenticated')::text, true); execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_anon() returns void language plpgsql as $f$ begin perform set_config('request.jwt.claims','',true); execute 'reset role'; execute 'set local role anon'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  create function pg_temp.expect(p_name text, p_sql text, p_state text) returns text language plpgsql as $f$ begin execute p_sql; return pg_temp.m(p_name||' [expected '||p_state||', got ok]', p_state='ok'); exception when others then return pg_temp.m(p_name||' [expected '||p_state||', got '||sqlstate||']', sqlstate=p_state); end $f$;

  insert into auth.users (id,email,aud,role,raw_user_meta_data)
  select t.u,'x-'||left(t.u::text,8)||'@notify-check.dev','authenticated','authenticated',json_build_object('first_name',t.nm,'last_name','T')::jsonb
  from (values (ad,'Ann'),(c1,'Cus')) t(u,nm);
  update public.profiles set role='admin' where id=ad;
  insert into public.restaurants (name,slug,status,base_delivery_fee,created_by) values ('RcA','rc-alpha','active',200,ad) returning id into ra;
  insert into public.categories (category_name,restaurant_id) values ('RC',ra) returning id into cat;
  insert into public.food_items (category_id,food_name,price,restaurant_id) values (cat,'RCF',500,ra) returning id into f1;
  perform pg_temp.as_user(c1);
  perform public.add_to_cart(f1,1);
  o := public.place_order('{"street_address":"1 T","city":"PH","state":"Rivers"}'::jsonb,'online');
  perform pg_temp.as_su();

  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous refused','select public.admin_payment_reconciliation(30)','42501');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('customer refused','select public.admin_payment_reconciliation(30)','42501');
  perform pg_temp.as_user(ad);
  r := r || pg_temp.expect('admin allowed','select public.admin_payment_reconciliation(30)','ok');

  perform pg_temp.as_su();
  update public.payments set payment_status='pending', created_at=now()-interval '3 hours' where order_id=o;
  perform pg_temp.as_user(ad);
  res := public.admin_payment_reconciliation(30);
  r := r || pg_temp.m('stale pending is flagged', exists (select 1 from jsonb_array_elements(res) e where (e->>'order_id')::bigint=o and e->>'issue'='stale_pending'));

  perform pg_temp.as_su();
  update public.payments set payment_status='paid', paid_at=now(), created_at=now(), amount=amount-1 where order_id=o;
  perform pg_temp.as_user(ad);
  res := public.admin_payment_reconciliation(30);
  r := r || pg_temp.m('amount mismatch is flagged', exists (select 1 from jsonb_array_elements(res) e where (e->>'order_id')::bigint=o and e->>'issue'='amount_mismatch'));

  perform pg_temp.as_su();
  update public.payments set amount=(select total_amount from public.orders where id=o) where order_id=o;
  update public.orders set order_status='cancelled' where id=o;
  perform pg_temp.as_user(ad);
  res := public.admin_payment_reconciliation(30);
  r := r || pg_temp.m('paid but cancelled order is flagged', exists (select 1 from jsonb_array_elements(res) e where (e->>'order_id')::bigint=o and e->>'issue'='paid_order_closed'));

  perform pg_temp.as_su();
  update public.orders set order_status='pending' where id=o;
  perform pg_temp.as_user(ad);
  res := public.admin_payment_reconciliation(30);
  r := r || pg_temp.m('a healthy paid order is NOT flagged', not exists (select 1 from jsonb_array_elements(res) e where (e->>'order_id')::bigint=o));
  r := r || pg_temp.m('result never contains a null issue', not exists (select 1 from jsonb_array_elements(res) e where e->>'issue' is null));

  perform pg_temp.as_su();
  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r,1), array_to_string(r, E'\n');
end $$;
