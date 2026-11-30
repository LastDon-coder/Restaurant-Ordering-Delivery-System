-- Tests for Google Maps feature 2 (database part): rider presence, ranked offers, the 3-minute cascade, the dispatch board,
-- privacy (no phone numbers / last names / history), customer stage. Run the WHOLE file; everything is rolled back and the
-- error at the bottom is the report ("FAILURES: 0" = all good).
-- NOTE: inside one transaction now() never advances, so "time passes" is simulated by moving timestamps back.
do $$
declare
  r text[] := '{}';
  ad uuid := gen_random_uuid(); oa uuid := gen_random_uuid(); sa uuid := gen_random_uuid(); ob uuid := gen_random_uuid();
  c1 uuid := gen_random_uuid(); c2 uuid := gen_random_uuid();
  r1 uuid := gen_random_uuid(); r2 uuid := gen_random_uuid(); r3 uuid := gen_random_uuid();
  ra bigint; rb bigint; rc bigint; o1 bigint; o2 bigint; o3 bigint; o4 bigint; o5 bigint;
  j jsonb; n int; of1 bigint; of2 bigint; e jsonb;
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
  -- reads that must see everything, whoever is "logged in"
  create function pg_temp.ost(p_order bigint, p_rider uuid) returns text language sql security definer as
    $f$ select status from public.delivery_offers where order_id = p_order and rider_id = p_rider order by id desc limit 1 $f$;
  create function pg_temp.pst(p_rider uuid) returns text language sql security definer as
    $f$ select status from public.rider_presence where rider_id = p_rider $f$;
  create function pg_temp.mkc(p_user uuid, p_rest bigint) returns bigint language plpgsql as $f$
  declare a bigint; o bigint;
  begin
    insert into public.addresses (user_id, street_address, city, state) values (p_user, '1 Secret Test St', 'Lagos', 'Lagos') returning id into a;
    insert into public.orders (user_id, restaurant_id, address_id, subtotal, delivery_fee, discount, total_amount,
                               delivery_street_address, delivery_city, delivery_state)
    values (p_user, p_rest, a, 1000, 200, 0, 1200, '1 Secret Test St', 'Lagos', 'Lagos') returning id into o;
    insert into public.payments (order_id, payment_method, amount) values (o, 'cash_on_delivery', 1200);
    update public.orders set order_status = 'confirmed' where id = o;
    return o;
  end $f$;
  create function pg_temp.isauto(p_order bigint, p_rider uuid) returns boolean language sql security definer as
    $f$ select auto from public.delivery_offers where order_id = p_order and rider_id = p_rider and status = 'offered' $f$;
  create function pg_temp.oid(p_order bigint, p_rider uuid, p_status text) returns bigint language sql security definer as
    $f$ select id from public.delivery_offers where order_id = p_order and rider_id = p_rider and status = p_status order by id desc limit 1 $f$;

  insert into auth.users (id, email, aud, role, raw_user_meta_data)
  select t.u, 'x-' || left(t.u::text, 8) || '@notify-check.dev', 'authenticated', 'authenticated', json_build_object('first_name', t.nm, 'last_name', 'Secretlast')::jsonb
  from (values (ad,'Ann'),(oa,'OwnA'),(sa,'StaffA'),(ob,'OwnB'),(c1,'Cus1'),(c2,'Cus2'),(r1,'Rid1'),(r2,'Rid2'),(r3,'Rid3')) t(u, nm);
  update public.profiles set role = 'admin' where id = ad;
  update public.profiles set role = 'staff' where id in (oa, sa, ob);
  update public.profiles set role = 'rider', phone = '08011112222' where id = r1;
  update public.profiles set role = 'rider', phone = '08033334444' where id = r2;
  update public.profiles set role = 'rider', phone = '08055556666' where id = r3;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, lat, lng) values ('Dispatch A', 'dp-alpha', 'active', 200, oa, 4.8156, 7.0498) returning id into ra;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by, lat, lng) values ('Dispatch B', 'dp-beta', 'active', 200, ob, 4.9, 7.1) returning id into rb;
  insert into public.restaurants (name, slug, status, base_delivery_fee, created_by) values ('Dispatch C no pin', 'dp-gamma', 'active', 200, ob) returning id into rc;
  insert into public.restaurant_members values (ra, oa, 'owner'), (ra, sa, 'staff'), (rb, ob, 'owner'), (rc, ob, 'owner');

  r := r || pg_temp.m('delivery_offers is published to Realtime', exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'delivery_offers'));
  r := r || pg_temp.m('rider_presence is NOT published (positions never go through Realtime)', not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'rider_presence'));
  r := r || pg_temp.m('the dispatch tick job is scheduled', exists (select 1 from cron.job where jobname = 'dispatch-tick'));

  ---------- going online / offline ----------
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('a customer cannot go online', 'select public.rider_set_status(''available'', 4.8, 7.0)', '42501');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot go online', 'select public.rider_set_status(''available'', 4.8, 7.0)', '42501');
  perform pg_temp.as_user(r1);
  r := r || pg_temp.expect('a made-up status is refused', 'select public.rider_set_status(''on_delivery'', 4.8, 7.0)', '22023');
  r := r || pg_temp.expect('going online needs a location', 'select public.rider_set_status(''available'')', '22023');
  r := r || pg_temp.expect('NaN location is refused', 'select public.rider_set_status(''available'', ''NaN''::float8, 7.0)', '22023');
  r := r || pg_temp.expect('a break before being online is refused', 'select public.rider_set_status(''busy'')', '55000');
  r := r || pg_temp.expect('an offline rider cannot send positions', 'select public.rider_update_presence(4.8, 7.0)', '55000');
  r := r || pg_temp.m('a never-online rider reads as offline', public.rider_get_presence() ->> 'status' = 'offline');
  -- r1 ~1 km, r2 ~3 km, r3 ~5 km north of the restaurant
  r := r || pg_temp.m('r1 goes online', public.rider_set_status('available', 4.8156 + 0.009, 7.0498, 8) ->> 'status' = 'available');
  perform pg_temp.as_user(r2);
  r := r || pg_temp.m('r2 goes online', public.rider_set_status('available', 4.8156 + 0.027, 7.0498) ->> 'status' = 'available');
  perform pg_temp.as_user(r3);
  r := r || pg_temp.m('r3 goes online', public.rider_set_status('available', 4.8156 + 0.045, 7.0498) ->> 'status' = 'available');

  ---------- position updates ----------
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('a second position within 3 seconds is ignored (throttle)', not public.rider_update_presence(5.0, 7.0));
  r := r || pg_temp.expect('latitude 95 is refused', 'select public.rider_update_presence(95, 7.0)', '22023');
  r := r || pg_temp.expect('a negative accuracy is refused', 'select public.rider_update_presence(4.8, 7.0, -5)', '22023');
  perform pg_temp.as_su();
  update public.rider_presence set updated_at = now() - interval '10 seconds' where rider_id = r1;
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('after 3+ seconds the position moves', public.rider_update_presence(4.8156 + 0.009, 7.0499, 6));
  perform pg_temp.as_su();
  update public.rider_presence set updated_at = now() where rider_id = r1;

  ---------- who can read presence ----------
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('a rider reads their own presence row', (select count(*) from public.rider_presence) = 1);
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('restaurant staff cannot read the presence table', (select count(*) from public.rider_presence) = 0);
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('a customer cannot read the presence table', (select count(*) from public.rider_presence) = 0);
  perform pg_temp.as_user(r1);
  r := r || pg_temp.expect('a rider cannot write the presence table directly', format('update public.rider_presence set lat = 1, lng = 1 where rider_id = %L', r1), '42501');
  r := r || pg_temp.expect('a rider cannot write offers directly', 'update public.delivery_offers set status = ''accepted''', '42501');

  ---------- the restaurant's rider list: first name, status, distance, current point only ----------
  perform pg_temp.as_user(sa);
  j := public.list_nearby_riders(ra);
  r := r || pg_temp.m('staff see the 3 online riders, nearest first', jsonb_array_length(j) = 3 and j -> 0 ->> 'first_name' = 'Rid1' and j -> 2 ->> 'first_name' = 'Rid3');
  r := r || pg_temp.m('...with first name, status and distance', (j -> 0 ->> 'status') = 'available' and abs((j -> 0 ->> 'distance_km')::numeric - 1.0) <= 0.1);
  r := r || pg_temp.m('...and NO phone number, last name or email', not (j::text ~* '0801111|0803333|0805555|Secretlast|@notify-check'));
  r := r || pg_temp.m('...only these fields are returned', (select array_agg(k order by k) from jsonb_object_keys(j -> 0) k)
                                                          = array['distance_km','first_name','lat','lng','rider_id','seconds_since_update','status']);
  r := r || pg_temp.expect('a radius of 0 is refused', format('select public.list_nearby_riders(%s, 0)', ra), '22023');
  r := r || pg_temp.expect('a restaurant with no pin gets a clear error', format('select public.list_nearby_riders(%s)', rc), 'P0002');
  perform pg_temp.as_user(ob);
  r := r || pg_temp.expect('another restaurant''s owner cannot use restaurant A''s list', format('select public.list_nearby_riders(%s)', ra), 'P0002');
  r := r || pg_temp.expect('restaurant C (no pin) says to set the location first', format('select public.list_nearby_riders(%s)', rc), '55000');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('a customer cannot see riders', format('select public.list_nearby_riders(%s)', ra), 'P0002');
  perform pg_temp.as_anon();
  r := r || pg_temp.expect('anonymous cannot see riders', format('select public.list_nearby_riders(%s)', ra), '42501');

  ---------- the server-only ranking steps ----------
  perform pg_temp.as_su();
  o1 := pg_temp.mkc(c1, ra);
  perform pg_temp.as_user(oa);
  r := r || pg_temp.expect('the owner cannot call dispatch_candidates directly', format('select public.dispatch_candidates(%L, %s)', oa, o1), '42501');
  r := r || pg_temp.expect('the owner cannot call dispatch_set_ranking directly', format('select public.dispatch_set_ranking(%L, %s, ''[]'')', oa, o1), '42501');
  perform pg_temp.as_su();
  j := public.dispatch_candidates(oa, o1);
  r := r || pg_temp.m('candidates: restaurant pin + 3 riders nearest first', j -> 'restaurant' ->> 'name' = 'Dispatch A' and jsonb_array_length(j -> 'riders') = 3
                                                                          and (j -> 'riders' -> 0 ->> 'rider_id') = r1::text);
  r := r || pg_temp.m('candidates: no phone or names', not (j::text ~* '0801111|Secretlast|Rid1'));
  r := r || pg_temp.expect('candidates: a stranger''s id is refused', format('select public.dispatch_candidates(%L, %s)', ob, o1), 'P0002');
  r := r || pg_temp.expect('candidates: a customer''s id is refused', format('select public.dispatch_candidates(%L, %s)', c1, o1), 'P0002');
  r := r || pg_temp.expect('candidates: staff of the restaurant may ask', format('select public.dispatch_candidates(%L, %s)', sa, o1), 'ok');
  -- Google says: r2 is actually the fastest by road (heavy traffic near r1)
  n := public.dispatch_set_ranking(sa, o1, jsonb_build_array(
         jsonb_build_object('rider_id', r1, 'eta_seconds', 420, 'distance_m', 1200, 'source', 'google'),
         jsonb_build_object('rider_id', r2, 'eta_seconds', 240, 'distance_m', 3500, 'source', 'google'),
         jsonb_build_object('rider_id', r3, 'eta_seconds', 600, 'distance_m', 6000, 'source', 'estimate'),
         jsonb_build_object('rider_id', gen_random_uuid(), 'eta_seconds', 10, 'distance_m', 10, 'source', 'google'),
         jsonb_build_object('rider_id', r1, 'eta_seconds', -5, 'distance_m', 10, 'source', 'google')));
  r := r || pg_temp.m('ranking stored: 3 real riders (a stranger id and a bad row are skipped)', n = 3);
  r := r || pg_temp.m('ranking order follows driving time: r2, r1, r3',
    (select array_agg(rider_id order by rank) from public.delivery_offers where order_id = o1 and status = 'queued') = array[r2, r1, r3]);
  r := r || pg_temp.expect('ranking: a stranger''s id is refused', format('select public.dispatch_set_ranking(%L, %s, ''[]'')', ob, o1), 'P0002');
  r := r || pg_temp.expect('ranking: not an array is refused', format('select public.dispatch_set_ranking(%L, %s, ''{}'')', sa, o1), '22023');

  ---------- the restaurant picks a rider manually (not the nearest) ----------
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('a customer cannot offer a job', format('select public.dispatch_offer(%s, %L)', o1, r1), 'P0002');
  perform pg_temp.as_user(ob);
  r := r || pg_temp.expect('another restaurant cannot offer a job', format('select public.dispatch_offer(%s, %L)', o1, r1), 'P0002');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.expect('a rider not in the ranking is refused', format('select public.dispatch_offer(%s, %L)', o1, gen_random_uuid()), '22023');
  r := r || pg_temp.expect('staff offer the job to r1 (manual choice)', format('select public.dispatch_offer(%s, %L)', o1, r1), 'ok');
  r := r || pg_temp.expect('a second offer while one waits is refused', format('select public.dispatch_offer(%s, %L)', o1, r2), '55000');
  perform pg_temp.as_su();
  r := r || pg_temp.m('the offer expires in about 3 minutes', (select expires_at - now() between interval '179 seconds' and interval '181 seconds' from public.delivery_offers where order_id = o1 and rider_id = r1 and status = 'offered'));
  r := r || pg_temp.m('...marked as manual, with who chose', (select not auto and offered_by = sa from public.delivery_offers where order_id = o1 and rider_id = r1 and status = 'offered'));

  ---------- what the rider sees ----------
  perform pg_temp.as_user(r1);
  j := public.get_my_offers();
  r := r || pg_temp.m('r1 sees one offer with a countdown', jsonb_array_length(j) = 1 and (j -> 0 ->> 'seconds_left')::int between 170 and 180 and (j -> 0 ->> 'eta_minutes') = '7');
  r := r || pg_temp.m('...pickup place and fee, but NOT the customer''s address, name or phone', j::text ~ 'Dispatch A' and not (j::text ~* 'Secret|Cus1|Secretlast'));
  perform pg_temp.as_user(r2);
  r := r || pg_temp.m('r2 sees no offers', jsonb_array_length(public.get_my_offers()) = 0);
  r := r || pg_temp.expect('r2 cannot answer r1''s offer', format('select public.rider_respond_offer(%s, true)', pg_temp.oid(o1, r1, 'offered')), 'P0002');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.expect('a customer cannot read offers', 'select public.get_my_offers()', '42501');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('staff can see the offer row (no contact details in it)', (select count(*) from public.delivery_offers where order_id = o1 and status = 'offered') = 1);
  perform pg_temp.as_user(ob);
  r := r || pg_temp.m('another restaurant sees no offers', (select count(*) from public.delivery_offers) = 0);
  perform pg_temp.as_user(c2);
  r := r || pg_temp.m('an unrelated customer sees no offers', (select count(*) from public.delivery_offers) = 0);

  ---------- decline -> the cascade goes to the NEXT NEAREST ranked rider (r2, rank 1) ----------
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('r1 declines', public.rider_respond_offer((select id from public.delivery_offers where order_id = o1 and rider_id = r1 and status = 'offered'), false) ->> 'result' = 'declined');
  r := r || pg_temp.m('...r1 is recorded as declined', pg_temp.ost(o1, r1) = 'declined');
  r := r || pg_temp.m('...r2 (best ETA left) is offered automatically', pg_temp.ost(o1, r2) = 'offered');
  r := r || pg_temp.m('...and flagged as an automatic offer', pg_temp.isauto(o1, r2));
  r := r || pg_temp.expect('r1 cannot answer the same offer twice', format('select public.rider_respond_offer((select id from public.delivery_offers where order_id = %s and rider_id = %L order by id desc limit 1), true)', o1, r1), '55000');

  ---------- no answer in 3 minutes -> next rider (r3); expiry also happens lazily when anyone reads ----------
  perform pg_temp.as_su();
  update public.delivery_offers set expires_at = now() - interval '1 second' where order_id = o1 and rider_id = r2 and status = 'offered';
  perform pg_temp.as_user(r2);
  r := r || pg_temp.expect('r2 answering after the 3 minutes is refused', format('select public.rider_respond_offer((select id from public.delivery_offers where order_id = %s and rider_id = %L and status = ''offered''), true)', o1, r2), '55000');
  perform pg_temp.as_user(r3);
  j := public.get_my_offers();
  r := r || pg_temp.m('r3 reading their offers triggers the expiry: r2 expired, r3 offered', pg_temp.ost(o1, r2) = 'expired' and jsonb_array_length(j) = 1);
  perform pg_temp.as_user(sa);
  e := (select x from jsonb_array_elements(public.get_dispatch_board(ra)) x where (x ->> 'order_id')::bigint = o1);
  r := r || pg_temp.m('board: assigned (offer out), with first name and countdown', e ->> 'dispatch_state' = 'assigned' and e ->> 'rider_first_name' = 'Rid3' and (e -> 'offer' ->> 'seconds_left')::int > 0);
  r := r || pg_temp.m('board: no phone number or last name anywhere', not (e::text ~* '0805555|Secretlast'));

  ---------- accept -> a delivery exists ----------
  perform pg_temp.as_user(r3);
  r := r || pg_temp.m('r3 accepts', public.rider_respond_offer((select id from public.delivery_offers where order_id = o1 and rider_id = r3 and status = 'offered'), true) ->> 'result' = 'accepted');
  perform pg_temp.as_su();
  r := r || pg_temp.m('...a delivery now exists for r3 in status assigned', (select rider_id = r3 and delivery_status = 'assigned' from public.deliveries where order_id = o1));
  r := r || pg_temp.m('...the offer is accepted and nothing else stays open', pg_temp.ost(o1, r3) = 'accepted'
                      and not exists (select 1 from public.delivery_offers where order_id = o1 and status in ('queued', 'offered')));
  r := r || pg_temp.m('...r3 is busy', pg_temp.pst(r3) = 'busy');
  perform pg_temp.as_user(sa);
  e := (select x from jsonb_array_elements(public.get_dispatch_board(ra)) x where (x ->> 'order_id')::bigint = o1);
  r := r || pg_temp.m('board: accepted', e ->> 'dispatch_state' = 'accepted' and e ->> 'rider_first_name' = 'Rid3');
  perform pg_temp.as_user(c1);
  j := public.get_order_stage(o1);
  r := r || pg_temp.m('customer sees only a stage: rider_assigned', j = '{"stage":"rider_assigned"}'::jsonb);
  perform pg_temp.as_user(c2);
  r := r || pg_temp.expect('another customer cannot read this order''s stage', format('select public.get_order_stage(%s)', o1), 'P0002');
  perform pg_temp.as_user(r3);
  r := r || pg_temp.expect('a busy rider cannot go offline mid-job', 'select public.rider_set_status(''offline'')', '55000');

  ---------- pickup and delivery move the rider's status and the stages ----------
  perform pg_temp.as_su();
  update public.orders set order_status = 'preparing' where id = o1;
  update public.orders set order_status = 'ready_for_delivery' where id = o1;
  perform pg_temp.as_user(r3);
  perform public.update_delivery_status(o1, 'picked_up');
  r := r || pg_temp.m('picked up: r3 is on_delivery', pg_temp.pst(r3) = 'on_delivery');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('customer stage: on_the_way', public.get_order_stage(o1) = '{"stage":"on_the_way"}'::jsonb);
  perform pg_temp.as_user(sa);
  e := (select x from jsonb_array_elements(public.get_dispatch_board(ra)) x where (x ->> 'order_id')::bigint = o1);
  r := r || pg_temp.m('board: picked_up', e ->> 'dispatch_state' = 'picked_up');
  perform pg_temp.as_user(r3);
  perform public.update_delivery_status(o1, 'delivered');
  r := r || pg_temp.m('delivered: r3 is available again', pg_temp.pst(r3) = 'available');
  perform pg_temp.as_user(c1);
  r := r || pg_temp.m('customer stage: delivered', public.get_order_stage(o1) = '{"stage":"delivered"}'::jsonb);
  perform pg_temp.as_user(sa);
  e := (select x from jsonb_array_elements(public.get_dispatch_board(ra)) x where (x ->> 'order_id')::bigint = o1);
  r := r || pg_temp.m('board: delivered', e ->> 'dispatch_state' = 'delivered');

  ---------- everyone says no -> back to pending with the reason ----------
  perform pg_temp.as_su();
  o2 := pg_temp.mkc(c2, ra);
  perform public.dispatch_set_ranking(sa, o2, jsonb_build_array(jsonb_build_object('rider_id', r1, 'eta_seconds', 300, 'distance_m', 1000, 'source', 'google')));
  perform pg_temp.as_user(sa);
  perform public.dispatch_offer(o2, r1);
  perform pg_temp.as_user(r1);
  perform public.rider_respond_offer((select id from public.delivery_offers where order_id = o2 and status = 'offered'), false);
  perform pg_temp.as_user(sa);
  e := (select x from jsonb_array_elements(public.get_dispatch_board(ra)) x where (x ->> 'order_id')::bigint = o2);
  r := r || pg_temp.m('board: queue used up -> pending again, reason "declined"', e ->> 'dispatch_state' = 'pending' and e ->> 'last_outcome' = 'declined' and (e ->> 'queue_count') = '0');
  r := r || pg_temp.m('customer stage while pending: finding_rider', public.get_order_stage(o2) = '{"stage":"finding_rider"}'::jsonb);
  perform pg_temp.as_su();
  r := r || pg_temp.m('a rider who declined is left out of the next candidate list', not exists (
    select 1 from jsonb_array_elements(public.dispatch_candidates(sa, o2) -> 'riders') x where x ->> 'rider_id' = r1::text));

  ---------- cancel ----------
  o3 := pg_temp.mkc(c1, ra);
  perform public.dispatch_set_ranking(sa, o3, jsonb_build_array(
    jsonb_build_object('rider_id', r1, 'eta_seconds', 300, 'distance_m', 1000, 'source', 'google'),
    jsonb_build_object('rider_id', r2, 'eta_seconds', 400, 'distance_m', 2000, 'source', 'google')));
  perform pg_temp.as_user(sa);
  perform public.dispatch_offer(o3, r2);
  perform pg_temp.as_user(ob);
  r := r || pg_temp.expect('another restaurant cannot cancel the offer', format('select public.dispatch_cancel(%s)', o3), 'P0002');
  perform pg_temp.as_user(sa);
  perform public.dispatch_cancel(o3);
  perform pg_temp.as_su();
  r := r || pg_temp.m('cancel withdraws the offer and the queue', pg_temp.ost(o3, r2) = 'cancelled' and pg_temp.ost(o3, r1) = 'cancelled');

  ---------- an order that is cancelled voids its offers ----------
  o4 := pg_temp.mkc(c2, ra);
  perform public.dispatch_set_ranking(sa, o4, jsonb_build_array(jsonb_build_object('rider_id', r1, 'eta_seconds', 300, 'distance_m', 1000, 'source', 'google')));
  update public.orders set order_status = 'cancelled' where id = o4;
  r := r || pg_temp.m('order cancelled -> queued offers are cancelled', pg_temp.ost(o4, r1) = 'cancelled');
  perform pg_temp.as_user(sa);
  r := r || pg_temp.expect('no rider can be asked for a cancelled order', format('select public.dispatch_offer(%s, %L)', o4, r1), '55000');

  ---------- a direct assignment (admin / legacy) voids offers and updates presence ----------
  perform pg_temp.as_su();
  o5 := pg_temp.mkc(c1, ra);
  perform public.dispatch_set_ranking(sa, o5, jsonb_build_array(
    jsonb_build_object('rider_id', r1, 'eta_seconds', 300, 'distance_m', 1000, 'source', 'google'),
    jsonb_build_object('rider_id', r2, 'eta_seconds', 400, 'distance_m', 2000, 'source', 'google')));
  perform pg_temp.as_user(sa);
  perform public.dispatch_offer(o5, r1);
  perform pg_temp.as_user(ad);
  perform public.assign_rider(o5, r2);
  perform pg_temp.as_su();
  r := r || pg_temp.m('direct assignment voids the waiting offer and the queue', pg_temp.ost(o5, r1) = 'cancelled' and pg_temp.ost(o5, r2) = 'cancelled');
  r := r || pg_temp.m('...and the assigned rider becomes busy', pg_temp.pst(r2) = 'busy');
  update public.deliveries set rider_id = r3 where order_id = o5;
  r := r || pg_temp.m('re-assigning frees the old rider and busies the new one', pg_temp.pst(r2) = 'available' and pg_temp.pst(r3) = 'busy');

  ---------- a break, and Offline deletes the position ----------
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('r1 takes a break: status busy', public.rider_set_status('busy') ->> 'status' = 'busy');
  perform pg_temp.as_su();
  r := r || pg_temp.m('a rider on a break is not a candidate', not exists (
    select 1 from jsonb_array_elements(public.dispatch_candidates(sa, o2) -> 'riders') x where x ->> 'rider_id' = r1::text));
  perform pg_temp.as_user(r1);
  r := r || pg_temp.m('back from the break: available again', public.rider_set_status('available', 4.8156 + 0.009, 7.0498) ->> 'status' = 'available');
  r := r || pg_temp.m('going offline works', public.rider_set_status('offline') ->> 'status' = 'offline');
  perform pg_temp.as_su();
  r := r || pg_temp.m('offline DELETES the position', (select lat is null and lng is null and accuracy_m is null from public.rider_presence where rider_id = r1));
  perform pg_temp.as_user(sa);
  r := r || pg_temp.m('an offline rider disappears from the restaurant''s list', not exists (
    select 1 from jsonb_array_elements(public.list_nearby_riders(ra)) x where x ->> 'first_name' = 'Rid1'));

  ---------- going offline withdraws a waiting offer ----------
  perform pg_temp.as_user(r2);
  perform public.rider_set_status('available', 4.8156 + 0.027, 7.0498);
  perform pg_temp.as_su();
  perform pg_temp.mkc(c1, ra);
  o2 := (select max(id) from public.orders where restaurant_id = ra);
  perform public.dispatch_set_ranking(sa, o2, jsonb_build_array(jsonb_build_object('rider_id', r2, 'eta_seconds', 300, 'distance_m', 1000, 'source', 'google')));
  perform pg_temp.as_user(sa);
  perform public.dispatch_offer(o2, r2);
  perform pg_temp.as_user(r2);
  perform public.rider_set_status('offline');
  perform pg_temp.as_su();
  r := r || pg_temp.m('a rider who goes offline withdraws their open offer', pg_temp.ost(o2, r2) = 'declined');

  ---------- phones that stopped reporting are switched off after 15 minutes ----------
  perform pg_temp.as_user(r2);
  perform public.rider_set_status('available', 4.8, 7.0);
  perform pg_temp.as_su();
  update public.rider_presence set updated_at = now() - interval '20 minutes' where rider_id = r2;
  perform private.dispatch_tick();
  r := r || pg_temp.m('a stale online rider is switched offline and the position deleted', (select status = 'offline' and lat is null from public.rider_presence where rider_id = r2));
  r := r || pg_temp.m('...but a rider mid-delivery is left alone', (select status = 'busy' from public.rider_presence where rider_id = r3)
                       or (select status from public.rider_presence where rider_id = r3) = 'busy');

  select count(*) into n from unnest(r) x where x like 'FAIL%';
  raise exception E'TEST REPORT\nFAILURES: %\nTOTAL: %\n%', n, array_length(r, 1), array_to_string(r, E'\n');
end $$;
