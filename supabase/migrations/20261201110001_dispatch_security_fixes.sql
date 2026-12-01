-- Security review fixes (Phase 9):
--  * rider_respond_offer locks the order before the offer, like every other writer, so Accept can no longer deadlock with Cancel.
--  * Going offline or on a break hands a waiting offer to the next rider immediately (it used to wait for staff).
--  * list_nearby_riders returns exact coordinates only for AVAILABLE riders (not for busy / on-delivery riders).
--  * A rider's phone is shown to the restaurant only when that rider ACCEPTED an offer for the order (a direct assignment does not show it).
create or replace function public.rider_set_status(p_status text, p_lat double precision default null, p_lng double precision default null, p_accuracy real default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); v_active boolean; v_now text; v_orders bigint[]; v_o bigint;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  if p_status is null or p_status not in ('available', 'busy', 'offline') then
    raise exception 'Status must be available, busy or offline' using errcode = '22023';
  end if;
  v_active := exists (select 1 from public.deliveries d where d.rider_id = v_uid and d.delivery_status in ('assigned', 'picked_up', 'out_for_delivery'));

  if p_status = 'offline' then
    if v_active then raise exception 'Finish your current delivery before going offline' using errcode = '55000'; end if;
    update public.rider_presence set status = 'offline', manual_busy = false, lat = null, lng = null, accuracy_m = null, updated_at = now() where rider_id = v_uid;
    -- an offer waiting for this rider is withdrawn; the cascade moves on
    with w as (update public.delivery_offers set status = 'declined', responded_at = now() where rider_id = v_uid and status = 'offered' returning order_id)
      select coalesce(array_agg(order_id), '{}') into v_orders from w;
    foreach v_o in array v_orders loop perform private.dispatch_offer_next(v_o); end loop;
    return jsonb_build_object('status', 'offline');
  end if;

  if p_status = 'available' then
    if p_lat is null or p_lng is null or p_lat in ('NaN', 'Infinity', '-Infinity') or p_lng in ('NaN', 'Infinity', '-Infinity')
       or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
      raise exception 'Your location is needed to go online' using errcode = '22023';
    end if;
    insert into public.rider_presence as rp (rider_id, status, manual_busy, lat, lng, accuracy_m, updated_at)
    values (v_uid, 'available', false, p_lat, p_lng, p_accuracy, now())
    on conflict (rider_id) do update set manual_busy = false, lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, updated_at = now(),
      status = case when rp.status = 'offline' then 'available' else rp.status end;
  else   -- 'busy' = taking a break while staying online
    if not exists (select 1 from public.rider_presence where rider_id = v_uid and status <> 'offline') then
      raise exception 'Go online first' using errcode = '55000';
    end if;
    update public.rider_presence set manual_busy = true, updated_at = now() where rider_id = v_uid;
    -- a rider on a break cannot hold an offer
    with w as (update public.delivery_offers set status = 'declined', responded_at = now() where rider_id = v_uid and status = 'offered' returning order_id)
      select coalesce(array_agg(order_id), '{}') into v_orders from w;
  end if;
  perform private.refresh_presence(v_uid);
  if v_orders is not null then foreach v_o in array v_orders loop perform private.dispatch_offer_next(v_o); end loop; end if;
  select status into v_now from public.rider_presence where rider_id = v_uid;
  return jsonb_build_object('status', v_now);
end $$;

create or replace function public.rider_respond_offer(p_offer bigint, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); f record; o record; v_ord bigint;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  if p_offer is null or p_accept is null then raise exception 'offer and answer are required' using errcode = '22023'; end if;
  select order_id into v_ord from public.delivery_offers where id = p_offer and rider_id = v_uid;
  if found then perform 1 from public.orders where id = v_ord for update; end if;           -- lock order first, then the offer
  select id, order_id, status, expires_at into f from public.delivery_offers where id = p_offer and rider_id = v_uid for update;
  if not found then raise exception 'Offer not found' using errcode = 'P0002'; end if;      -- also hides other riders' offers
  if f.status <> 'offered' or f.expires_at <= now() then
    raise exception 'This offer is no longer open' using errcode = '55000';
  end if;

  if not p_accept then
    update public.delivery_offers set status = 'declined', responded_at = now() where id = f.id;
    perform private.dispatch_offer_next(f.order_id);               -- straight to the next-nearest rider
    return jsonb_build_object('result', 'declined');
  end if;

  select id, order_status into o from public.orders where id = f.order_id;
  if o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery') or exists (select 1 from public.deliveries where order_id = f.order_id) then
    raise exception 'This order no longer needs a rider' using errcode = '55000';
  end if;
  update public.delivery_offers set status = 'accepted', responded_at = now() where id = f.id;       -- first, so the trigger leaves it alone
  insert into public.deliveries (order_id, rider_id) values (f.order_id, v_uid);                     -- trigger: voids the rest, rider -> busy
  return jsonb_build_object('result', 'accepted', 'order_id', f.order_id);
end $$;

create or replace function public.list_nearby_riders(p_restaurant bigint, p_radius_km numeric default 10) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_lat double precision; v_lng double precision;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_restaurant is null or not (select private.is_member(p_restaurant)) then raise exception 'Restaurant not found' using errcode = 'P0002'; end if;
  if p_radius_km is null or p_radius_km < 1 or p_radius_km > 25 then raise exception 'Radius must be 1 to 25 km' using errcode = '22023'; end if;
  perform private.dispatch_expire();
  select lat, lng into v_lat, v_lng from public.restaurants where id = p_restaurant;
  if v_lat is null then raise exception 'Set the restaurant location first' using errcode = '55000'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'rider_id', t.rider_id, 'first_name', t.first_name, 'status', t.status,
             'distance_km', round(t.d::numeric, 1),
             'lat', case when t.status = 'available' then t.lat end, 'lng', case when t.status = 'available' then t.lng end,
             'seconds_since_update', t.age) order by t.d)
    from (
      select p.rider_id, pr.first_name, p.status, p.lat, p.lng, private.distance_km(v_lat, v_lng, p.lat, p.lng) as d,
             extract(epoch from now() - p.updated_at)::int as age
      from public.rider_presence p join public.profiles pr on pr.id = p.rider_id
      where p.status <> 'offline' and p.lat is not null and pr.is_active and p.updated_at > now() - interval '5 minutes'
        and private.distance_km(v_lat, v_lng, p.lat, p.lng) <= p_radius_km
      order by 6 limit 40
    ) t), '[]'::jsonb);
end $$;

create or replace function public.get_dispatch_board(p_restaurant bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_restaurant is null or not (select private.is_member(p_restaurant)) then raise exception 'Restaurant not found' using errcode = 'P0002'; end if;
  perform private.dispatch_expire();
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'order_id', t.id, 'order_status', t.order_status, 'created_at', t.created_at, 'total_amount', t.total_amount::text,
      'delivery_zone', t.delivery_zone_name, 'items', t.items,
      'dispatch_state', case
          when t.delivery_status = 'assigned' then 'accepted'
          when t.delivery_status in ('picked_up', 'out_for_delivery') then 'picked_up'
          when t.delivery_status = 'delivered' then 'delivered'
          when t.delivery_status = 'failed' then 'failed'
          when t.offer_id is not null then 'assigned'
          else 'pending' end,
      'rider_first_name', coalesce(t.d_rider, t.offer_rider),
      'rider_phone', case when t.d_accepted then t.d_phone end,
      'offer', case when t.offer_id is null then null else jsonb_build_object(
          'id', t.offer_id, 'expires_at', t.offer_expires, 'seconds_left', greatest(0, extract(epoch from t.offer_expires - now())::int),
          'eta_minutes', ceil(t.offer_eta / 60.0)::int, 'auto', t.offer_auto) end,
      'queue_count', t.queued,
      'last_outcome', case when t.delivery_status is null and t.offer_id is null and t.queued = 0 then t.last_outcome else null end
    ) order by t.created_at, t.id)
    from (
      select o.id, o.order_status, o.created_at, o.total_amount, o.delivery_zone_name,
             (select count(*) from public.order_items oi where oi.order_id = o.id) as items,
             d.delivery_status, drp.first_name as d_rider, drp.phone as d_phone,
             exists (select 1 from public.delivery_offers a where a.order_id = o.id and a.rider_id = d.rider_id and a.status = 'accepted') as d_accepted,
             ofr.id as offer_id, ofr.expires_at as offer_expires, ofr.eta_seconds as offer_eta, ofr.auto as offer_auto, orp.first_name as offer_rider,
             (select count(*) from public.delivery_offers q where q.order_id = o.id and q.status = 'queued') as queued,
             (select case l.status when 'declined' then 'declined' when 'expired' then 'expired' else null end
                from public.delivery_offers l where l.order_id = o.id and l.status in ('declined', 'expired', 'accepted', 'cancelled')
                order by l.id desc limit 1) as last_outcome
      from public.orders o
      left join public.deliveries d on d.order_id = o.id
      left join public.profiles drp on drp.id = d.rider_id
      left join public.delivery_offers ofr on ofr.order_id = o.id and ofr.status = 'offered'
      left join public.profiles orp on orp.id = ofr.rider_id
      where o.restaurant_id = p_restaurant
        and (o.order_status in ('confirmed', 'preparing', 'ready_for_delivery', 'out_for_delivery')
             or (o.order_status = 'delivered' and o.updated_at > now() - interval '2 hours'))
      order by o.created_at limit 60
    ) t), '[]'::jsonb);
end $$;
