-- Audit item 3.8 (payment and transaction integrity): extra cases around the payment webhook function.
-- Covers: a second successful charge for an already-paid order, a charge arriving after the order was cancelled,
-- an unsuccessful charge, and who is allowed to call the payment functions at all.
-- Run the WHOLE file; everything is rolled back; "FAILURES: 0" at the bottom means all good.
do $$
declare
  r text[] := '{}';
  c1 uuid := gen_random_uuid(); cat bigint; f1 bigint; o1 bigint; o2 bigint; o3 bigint; v jsonb; ref1 text; ref2 text; refc text; kobo bigint; n int;
begin
  create function pg_temp.m(p_name text, p_ok boolean) returns text language sql as
    $f$ select case when coalesce(p_ok, false) then 'PASS ' else 'FAIL ' end || p_name $f$;
  create function pg_temp.as_user(u uuid) returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', json_build_object('sub', u, 'role', 'authenticated')::text, true);
         execute 'reset role'; execute 'set local role authenticated'; end $f$;
  create function pg_temp.as_anon() returns void language plpgsql as
    $f$ begin perform set_config('request.jwt.claims', '', true); execute 'reset role'; execute 'set local role anon'; end $f$;
  create function pg_temp.as_service() returns void language plpgsql as $f$ begin execute 'reset role'; execute 'set local role service_role'; end $f$;
  create function pg_temp.as_su() returns void language plpgsql as $f$ begin execute 'reset role'; end $f$;
  create function pg_temp.expect(p_name text, p_sql text, p_state text) returns text language plpgsql as
    $f$ begin execute p_sql; return pg_temp.m(p_name || ' [expected ' || p_state || ', got ok]', p_state = 'ok');
        exception when others then return pg_temp.m(p_name || ' [expected ' || p_state || ', got ' || sqlstate || ']', sqlstate = p_state); end $f$;

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  values (c1, 'ph-c1@notify-check.dev', 'authenticated', 'authenticated', '{"first_name":"C","last_name":"One"}');
  insert into public.categories (category_name, restaurant_id) values ('PH-Cat', 1) returning id into cat;
  insert into public.food_items (category_id, food_name, price, restaurant_id) values (cat, 'PH-Food', 500.00, 1) returning id into f1;

  -- three online orders for the same customer
  perform pg_temp.as_user(c1);
  perform public.add_to_cart(f1, 1);
  o1 := public.place_order('{"street_address":"1 Test Rd","city":"PH","state":"Rivers"}'::jsonb, 'online');
  perform public.add_to_cart(f1, 1);
  o2 := public.place_order('{"street_address":"1 Test Rd","city":"PH","state":"Rivers"}'::jsonb, 'online');
  perform public.add_to_cart(f1, 1);
  o3 := public.place_order('{"street_address":"1 Test Rd","city":"PH","state":"Rivers"}'::jsonb, 'online');

  ---------- who may call the payment functions ----------
  r := r || pg_temp.expect('a signed-in customer cannot start a payment through the function directly', format('select public.pay_start(%L, %s)', c1, o1), '42501');
  r := r || pg_temp.expect('a signed-in customer cannot apply a charge', 'select public.pay_apply_charge(''ORD-1-0000000000000000'', 1, ''NGN'', true)', '42501');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot apply a charge', 'select public.pay_apply_charge(''ORD-1-0000000000000000'', 1, ''NGN'', true)', '42501');
  r := r || pg_temp.expect('anonymous cannot apply a refund update', 'select public.pay_apply_refund(''ORD-1-0000000000000000'', ''processed'', null)', '42501');

  ---------- order 1: paid once, then a second successful charge with another reference ----------
  perform pg_temp.as_service();
  v := public.pay_start(c1, o1); ref1 := v->>'reference'; kobo := (v->>'amount_kobo')::bigint;
  v := public.pay_start(c1, o1); ref2 := v->>'reference';
  r := r || pg_temp.m('a second attempt on the same order gets its own reference', ref1 is distinct from ref2);
  r := r || pg_temp.m('first charge marks the order paid', public.pay_apply_charge(ref1, kobo, 'NGN', true) ->> 'result' = 'paid');
  r := r || pg_temp.m('replay of the same reference is "already_paid"', public.pay_apply_charge(ref1, kobo, 'NGN', true) ->> 'result' = 'already_paid');
  r := r || pg_temp.m('a different reference paying the same order is flagged "duplicate_payment"', public.pay_apply_charge(ref2, kobo, 'NGN', true) ->> 'result' = 'duplicate_payment');
  r := r || pg_temp.m('...and the stored reference is still the first one', (select transaction_reference from public.payments where order_id = o1) = ref1);
  r := r || pg_temp.m('...and the payment is still marked paid once', (select count(*) from public.payments where order_id = o1 and payment_status = 'paid') = 1);

  ---------- order 2: unsuccessful charge ----------
  v := public.pay_start(c1, o2); refc := v->>'reference'; kobo := (v->>'amount_kobo')::bigint;
  r := r || pg_temp.m('an unsuccessful charge does not mark the order paid', public.pay_apply_charge(refc, kobo, 'NGN', false) ->> 'result' = 'not_successful'
                       and (select payment_status from public.payments where order_id = o2) <> 'paid');
  r := r || pg_temp.m('a malformed amount (0 kobo) is refused', public.pay_apply_charge(refc, 0, 'NGN', true) ->> 'result' = 'amount_mismatch');
  r := r || pg_temp.m('a lower-case currency code still has to be NGN', public.pay_apply_charge(refc, kobo, 'ngn', true) ->> 'result' = 'paid');

  ---------- order 3: cancelled before the charge arrives ----------
  v := public.pay_start(c1, o3); refc := v->>'reference'; kobo := (v->>'amount_kobo')::bigint;
  perform pg_temp.as_su();
  update public.orders set order_status = 'cancelled' where id = o3;
  perform pg_temp.as_service();
  r := r || pg_temp.m('a charge for a cancelled order is flagged "paid_order_closed" (admin must refund)', public.pay_apply_charge(refc, kobo, 'NGN', true) ->> 'result' = 'paid_order_closed');

  perform pg_temp.as_su();
  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
