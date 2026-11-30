-- Google Maps feature 2 (database part): rider presence (Online/Offline + live position), ranked offers with a 3-minute
-- accept window that cascades to the next-nearest rider, and the restaurant's dispatch board.
--
-- HOW A DELIVERY NOW FLOWS (the five statuses the restaurant sees)
--   pending   no rider asked yet            -> restaurant opens "Find rider": the server ranks online riders by real driving time
--   assigned  an offer is out (3 minutes)    -> the chosen rider sees it and taps Accept / Decline
--   accepted  rider accepted                 -> a `deliveries` row is created (delivery_status = 'assigned'), rider becomes busy
--   picked_up rider collected the food       -> existing update_delivery_status (customer tracking starts)
--   delivered
--   If the rider declines or lets the 3 minutes run out, the NEXT-nearest ranked rider is offered automatically.
--   The old direct staff "assign_rider" still works for admins/legacy; the triggers below keep offers and presence consistent.
--
-- PRIVACY (decided with the owner)
--   * A rider's position exists only while they are Online. Going Offline deletes it (lat/lng set to NULL). No history table.
--   * Restaurants get: first name, status, distance and the CURRENT point of online riders near them. Never a phone number,
--     last name, email or any past positions. Customers get only a stage ("finding a rider", "on the way"), never who or where.
--   * rider_presence has no direct grants for anyone but the rider; every read goes through a function that hand-picks columns.

---------------------------------------------------------------- rider presence
create table public.rider_presence (
  rider_id    uuid primary key references public.profiles (id) on delete cascade,
  status      text not null default 'offline' check (status in ('available', 'busy', 'on_delivery', 'offline')),
  manual_busy boolean not null default false,          -- rider tapped "Take a break"
  lat         double precision check (lat between -90 and 90),
  lng         double precision check (lng between -180 and 180),
  accuracy_m  real check (accuracy_m is null or accuracy_m between 0 and 100000),
  updated_at  timestamptz not null default now(),
  constraint chk_presence_pair check ((lat is null) = (lng is null)),
  constraint chk_offline_has_no_location check (status <> 'offline' or lat is null)     -- Offline = position deleted
);
create index idx_rider_presence_status on public.rider_presence (status, updated_at);
alter table public.rider_presence enable row level security;
create policy rider_presence_own on public.rider_presence for select to authenticated using (rider_id = (select auth.uid()));
revoke all on public.rider_presence from public, anon, authenticated;
grant select on public.rider_presence to authenticated;      -- RLS: only your own row
grant all on public.rider_presence to service_role;

---------------------------------------------------------------- offers (the ranking IS the queue)
create table public.delivery_offers (
  id            bigint generated always as identity primary key,
  order_id      bigint not null references public.orders (id) on delete restrict,
  restaurant_id bigint not null references public.restaurants (id) on delete restrict,
  rider_id      uuid   not null references public.profiles (id) on delete cascade,
  rank          integer not null check (rank >= 1),                -- 1 = closest by driving time
  eta_seconds   integer not null check (eta_seconds between 0 and 86400),   -- rider -> restaurant
  distance_m    integer not null check (distance_m between 0 and 1000000),
  source        text not null check (source in ('google', 'estimate')),
  status        text not null default 'queued'
                check (status in ('queued', 'offered', 'accepted', 'declined', 'expired', 'cancelled', 'skipped')),
  auto          boolean not null default false,                    -- true = offered by the cascade, not picked by staff
  offered_by    uuid references public.profiles (id) on delete set null,
  created_at    timestamptz not null default now(),
  offered_at    timestamptz,
  expires_at    timestamptz,
  responded_at  timestamptz,
  constraint chk_offer_open_has_expiry check (status <> 'offered' or expires_at is not null)
);
create unique index uq_offer_one_open_per_order on public.delivery_offers (order_id) where status = 'offered';
create unique index uq_offer_one_open_per_rider on public.delivery_offers (rider_id) where status = 'offered';
create unique index uq_offer_live_row_per_rider_order on public.delivery_offers (order_id, rider_id) where status in ('queued', 'offered');
create index idx_offers_order on public.delivery_offers (order_id, status, rank);
create index idx_offers_restaurant on public.delivery_offers (restaurant_id, status);
create index idx_offers_rider on public.delivery_offers (rider_id, status);
create index idx_offers_offered_by on public.delivery_offers (offered_by);
create index idx_offers_expiry on public.delivery_offers (expires_at) where status = 'offered';

alter table public.delivery_offers enable row level security;
create policy delivery_offers_select on public.delivery_offers for select to authenticated
  using (rider_id = (select auth.uid()) or (select private.is_member(restaurant_id)));
revoke all on public.delivery_offers from public, anon, authenticated;
grant select on public.delivery_offers to authenticated;
grant all on public.delivery_offers to service_role;
-- Realtime only "nudges" the pages to re-read; the rows hold no contact details.
alter publication supabase_realtime add table public.delivery_offers;

---------------------------------------------------------------- internal helpers
-- Recompute a rider's status from their deliveries (never touches an Offline rider).
create function private.refresh_presence(p_rider uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  select case
           when exists (select 1 from public.deliveries d where d.rider_id = p_rider and d.delivery_status in ('picked_up', 'out_for_delivery')) then 'on_delivery'
           when exists (select 1 from public.deliveries d where d.rider_id = p_rider and d.delivery_status = 'assigned') then 'busy'
           when p.manual_busy then 'busy'
           else 'available' end
    into v_status from public.rider_presence p where p.rider_id = p_rider and p.status <> 'offline';
  if v_status is not null then
    update public.rider_presence set status = v_status where rider_id = p_rider and status is distinct from v_status;
  end if;
end $$;

-- Offer the order to the nearest queued rider who is STILL available and fresh (position updated in the last 2 minutes).
-- Riders who went offline, got busy, or have another offer waiting are skipped. No usable rider left = queue emptied.
create function private.dispatch_offer_next(p_order bigint) returns bigint
language plpgsql security definer set search_path = '' as $$
declare o record; c record;
begin
  select order_status into o from public.orders where id = p_order;
  if not found or o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery')
     or exists (select 1 from public.deliveries where order_id = p_order) then
    update public.delivery_offers set status = 'cancelled', responded_at = now() where order_id = p_order and status in ('queued', 'offered');
    return null;
  end if;
  if exists (select 1 from public.delivery_offers where order_id = p_order and status = 'offered') then return null; end if;
  for c in
    select oo.id from public.delivery_offers oo
    join public.rider_presence p on p.rider_id = oo.rider_id
    join public.profiles pr on pr.id = oo.rider_id
    where oo.order_id = p_order and oo.status = 'queued'
      and p.status = 'available' and p.updated_at > now() - interval '120 seconds' and pr.is_active
      and not exists (select 1 from public.delivery_offers x where x.rider_id = oo.rider_id and x.status = 'offered')
    order by oo.rank, oo.id
  loop
    begin
      update public.delivery_offers set status = 'offered', auto = true, offered_at = now(),
             expires_at = now() + interval '3 minutes' where id = c.id;
      return c.id;
    exception when unique_violation then null;      -- someone else just offered this rider a job: try the next one
    end;
  end loop;
  update public.delivery_offers set status = 'skipped', responded_at = now() where order_id = p_order and status = 'queued';
  return null;
end $$;

-- Close every offer whose 3 minutes are up and cascade each order to its next rider. Safe to call as often as you like.
create function private.dispatch_expire() returns integer
language plpgsql security definer set search_path = '' as $$
declare x record; n integer := 0;
begin
  for x in select id, order_id from public.delivery_offers where status = 'offered' and expires_at <= now() order by id for update skip locked loop
    update public.delivery_offers set status = 'expired', responded_at = now() where id = x.id;
    perform private.dispatch_offer_next(x.order_id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- Every 15 s: expire offers, and switch riders Offline whose phone stopped reporting for 15 minutes (page closed, battery died)
-- unless they are mid-delivery. Going offline deletes the position.
create function private.dispatch_tick() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  n := private.dispatch_expire();
  update public.rider_presence p set status = 'offline', lat = null, lng = null, accuracy_m = null, manual_busy = false, updated_at = now()
   where p.status in ('available', 'busy') and p.updated_at < now() - interval '15 minutes'
     and not exists (select 1 from public.deliveries d where d.rider_id = p.rider_id and d.delivery_status in ('assigned', 'picked_up', 'out_for_delivery'));
  return n;
end $$;
revoke execute on function private.refresh_presence(uuid), private.dispatch_offer_next(bigint), private.dispatch_expire(), private.dispatch_tick()
  from public, anon, authenticated;

select cron.schedule('dispatch-tick', '15 seconds', $$select private.dispatch_tick()$$);
select cron.schedule('purge-old-offers', '41 3 * * *',
  $$delete from public.delivery_offers where status not in ('queued', 'offered') and created_at < now() - interval '30 days'$$);

---------------------------------------------------------------- triggers that keep everything consistent
-- A delivery now exists (accepted offer, or a direct assignment): other offers for that order are void; rider status updates.
create function private.trg_delivery_dispatch_sync() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'INSERT' then
    update public.delivery_offers set status = 'cancelled', responded_at = now() where order_id = new.order_id and status in ('queued', 'offered');
  end if;
  perform private.refresh_presence(new.rider_id);
  if tg_op = 'UPDATE' and old.rider_id is distinct from new.rider_id then perform private.refresh_presence(old.rider_id); end if;
  return null;
end $$;
create trigger trg_deliveries_dispatch_sync after insert or update of delivery_status, rider_id on public.deliveries
  for each row execute function private.trg_delivery_dispatch_sync();

-- An order that is cancelled / rejected / failed / delivered has no use for offers.
create function private.trg_order_close_offers() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.order_status in ('cancelled', 'rejected', 'failed', 'delivered', 'out_for_delivery') and old.order_status is distinct from new.order_status then
    update public.delivery_offers set status = 'cancelled', responded_at = now() where order_id = new.id and status in ('queued', 'offered');
  end if;
  return null;
end $$;
create trigger trg_orders_close_offers after update of order_status on public.orders
  for each row execute function private.trg_order_close_offers();
revoke execute on function private.trg_delivery_dispatch_sync(), private.trg_order_close_offers() from public, anon, authenticated;

---------------------------------------------------------------- rider: Online / Offline / break, live position
create function public.rider_set_status(p_status text, p_lat double precision default null, p_lng double precision default null, p_accuracy real default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); v_active boolean; v_now text;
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
    update public.delivery_offers set status = 'declined', responded_at = now() where rider_id = v_uid and status = 'offered';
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
    update public.delivery_offers set status = 'declined', responded_at = now() where rider_id = v_uid and status = 'offered';
  end if;
  perform private.refresh_presence(v_uid);
  select status into v_now from public.rider_presence where rider_id = v_uid;
  return jsonb_build_object('status', v_now);
end $$;

-- Called every ~10 s by the rider's open page while Online. Throttled to one write per 3 s. Returns true if stored.
create function public.rider_update_presence(p_lat double precision, p_lng double precision, p_accuracy real default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); v_n integer;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  if p_lat is null or p_lng is null or p_lat in ('NaN', 'Infinity', '-Infinity') or p_lng in ('NaN', 'Infinity', '-Infinity')
     or p_lat not between -90 and 90 or p_lng not between -180 and 180
     or (p_accuracy is not null and (p_accuracy::text = 'NaN' or p_accuracy < 0 or p_accuracy > 100000)) then
    raise exception 'Invalid location' using errcode = '22023';
  end if;
  update public.rider_presence set lat = p_lat, lng = p_lng, accuracy_m = p_accuracy, updated_at = now()
   where rider_id = v_uid and status <> 'offline' and updated_at < now() - interval '3 seconds';
  get diagnostics v_n = row_count;
  if v_n = 0 and not exists (select 1 from public.rider_presence where rider_id = v_uid and status <> 'offline') then
    raise exception 'You are offline' using errcode = '55000';
  end if;
  return v_n > 0;
end $$;

-- My own state (for the Online/Offline switch).
create function public.rider_get_presence() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  return coalesce((select jsonb_build_object('status', status, 'manual_busy', manual_busy, 'updated_at', updated_at)
                   from public.rider_presence where rider_id = v_uid), jsonb_build_object('status', 'offline', 'manual_busy', false));
end $$;

---------------------------------------------------------------- restaurant: who is around (no contact details, no history)
create function public.list_nearby_riders(p_restaurant bigint, p_radius_km numeric default 10) returns jsonb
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
             'distance_km', round(t.d::numeric, 1), 'lat', t.lat, 'lng', t.lng,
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

---------------------------------------------------------------- server-only: the Edge Function ranks riders with Google Routes
-- Step 1: who could take this order, and where are they? (service_role; the Edge Function names the user, we re-check it)
create function public.dispatch_candidates(p_user uuid, p_order bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o record; r record;
begin
  select ord.id, ord.restaurant_id, ord.order_status into o from public.orders ord where ord.id = p_order;
  if not found then raise exception 'Order not found' using errcode = 'P0002'; end if;
  if not (exists (select 1 from public.profiles where id = p_user and role = 'admin' and is_active)
          or exists (select 1 from public.restaurant_members m join public.profiles pr on pr.id = m.user_id
                     where m.restaurant_id = o.restaurant_id and m.user_id = p_user and pr.is_active)) then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  if o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery') or exists (select 1 from public.deliveries where order_id = p_order) then
    raise exception 'This order cannot be given to a rider right now' using errcode = '55000';
  end if;
  select id, name, lat, lng into r from public.restaurants where id = o.restaurant_id;
  if r.lat is null then raise exception 'Set the restaurant location first' using errcode = '55000'; end if;
  perform private.dispatch_expire();
  return jsonb_build_object(
    'restaurant', jsonb_build_object('id', r.id, 'name', r.name, 'lat', r.lat, 'lng', r.lng),
    'riders', coalesce((
      select jsonb_agg(jsonb_build_object('rider_id', p.rider_id, 'lat', p.lat, 'lng', p.lng,
               'straight_km', round(private.distance_km(r.lat, r.lng, p.lat, p.lng)::numeric, 2)) order by private.distance_km(r.lat, r.lng, p.lat, p.lng))
      from (select p2.* from public.rider_presence p2 join public.profiles pr on pr.id = p2.rider_id
            where p2.status = 'available' and p2.lat is not null and pr.is_active and p2.updated_at > now() - interval '120 seconds'
              and private.distance_km(r.lat, r.lng, p2.lat, p2.lng) <= 25
              and not exists (select 1 from public.delivery_offers x where x.order_id = p_order and x.rider_id = p2.rider_id and x.status = 'declined')
              and not exists (select 1 from public.delivery_offers x where x.rider_id = p2.rider_id and x.status = 'offered')
            order by private.distance_km(r.lat, r.lng, p2.lat, p2.lng) limit 25) p), '[]'::jsonb));
end $$;

-- Step 2: store the ranking. p_rankings = [{rider_id, eta_seconds, distance_m, source: 'google'|'estimate'}].
-- The browser never supplies these numbers, so a restaurant cannot jump a rider up the queue.
create function public.dispatch_set_ranking(p_user uuid, p_order bigint, p_rankings jsonb) returns integer
language plpgsql security definer set search_path = '' as $$
declare o record; n integer := 0; e record;
begin
  select ord.id, ord.restaurant_id, ord.order_status into o from public.orders ord where ord.id = p_order for update;
  if not found then raise exception 'Order not found' using errcode = 'P0002'; end if;
  if not (exists (select 1 from public.profiles where id = p_user and role = 'admin' and is_active)
          or exists (select 1 from public.restaurant_members m join public.profiles pr on pr.id = m.user_id
                     where m.restaurant_id = o.restaurant_id and m.user_id = p_user and pr.is_active)) then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  if o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery') or exists (select 1 from public.deliveries where order_id = p_order) then
    raise exception 'This order cannot be given to a rider right now' using errcode = '55000';
  end if;
  if p_rankings is null or jsonb_typeof(p_rankings) <> 'array' or jsonb_array_length(p_rankings) > 30 then
    raise exception 'rankings must be an array of at most 30' using errcode = '22023';
  end if;
  delete from public.delivery_offers where order_id = p_order and status = 'queued';      -- replace the old queue, keep any open offer
  for e in
    select (x ->> 'rider_id')::uuid as rider_id, (x ->> 'eta_seconds')::int as eta_seconds, (x ->> 'distance_m')::int as distance_m, x ->> 'source' as source
    from jsonb_array_elements(p_rankings) x
    order by (x ->> 'eta_seconds')::int, (x ->> 'distance_m')::int
  loop
    continue when e.source not in ('google', 'estimate') or e.eta_seconds not between 0 and 86400 or e.distance_m not between 0 and 1000000;
    continue when not exists (select 1 from public.rider_presence p join public.profiles pr on pr.id = p.rider_id
                              where p.rider_id = e.rider_id and p.status = 'available' and pr.is_active and pr.role = 'rider'
                                and p.updated_at > now() - interval '120 seconds');
    continue when exists (select 1 from public.delivery_offers x where x.order_id = p_order and x.rider_id = e.rider_id and x.status in ('offered', 'declined'));
    n := n + 1;
    insert into public.delivery_offers (order_id, restaurant_id, rider_id, rank, eta_seconds, distance_m, source)
    values (p_order, o.restaurant_id, e.rider_id, n, e.eta_seconds, e.distance_m, e.source);
  end loop;
  return n;
end $$;
revoke execute on function public.dispatch_candidates(uuid, bigint), public.dispatch_set_ranking(uuid, bigint, jsonb) from public, anon, authenticated;
grant  execute on function public.dispatch_candidates(uuid, bigint), public.dispatch_set_ranking(uuid, bigint, jsonb) to service_role;

---------------------------------------------------------------- restaurant: pick a rider, cancel, board
create function public.dispatch_offer(p_order bigint, p_rider uuid) returns bigint
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); o record; q record; v_id bigint;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_order is null or p_rider is null then raise exception 'order and rider are required' using errcode = '22023'; end if;
  select id, restaurant_id, order_status into o from public.orders where id = p_order for update;
  if not found or not (select private.is_member(o.restaurant_id)) then raise exception 'Order not found' using errcode = 'P0002'; end if;
  if o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery') then
    raise exception 'A rider can be asked only while the order is confirmed, preparing or ready for delivery (now: %)', o.order_status using errcode = '55000';
  end if;
  if exists (select 1 from public.deliveries where order_id = p_order) then raise exception 'This order already has a rider' using errcode = '55000'; end if;
  perform private.dispatch_expire();
  if exists (select 1 from public.delivery_offers where order_id = p_order and status = 'offered') then
    raise exception 'An offer is already waiting for a rider''s answer' using errcode = '55000';
  end if;
  select id into q from public.delivery_offers where order_id = p_order and rider_id = p_rider and status = 'queued';
  if not found then raise exception 'Refresh the rider list first, that rider is not in the current ranking' using errcode = '22023'; end if;
  if not exists (select 1 from public.rider_presence p join public.profiles pr on pr.id = p.rider_id
                 where p.rider_id = p_rider and p.status = 'available' and pr.is_active and p.updated_at > now() - interval '120 seconds') then
    raise exception 'That rider is no longer available' using errcode = '55000';
  end if;
  if exists (select 1 from public.delivery_offers where rider_id = p_rider and status = 'offered') then
    raise exception 'That rider already has an offer waiting' using errcode = '55000';
  end if;
  update public.delivery_offers set status = 'offered', auto = false, offered_by = v_uid, offered_at = now(), expires_at = now() + interval '3 minutes'
   where id = q.id returning id into v_id;
  return v_id;
end $$;

-- Withdraw the waiting offer and the rest of the queue (e.g. the restaurant wants a different rider).
create function public.dispatch_cancel(p_order bigint) returns void
language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select id, restaurant_id into o from public.orders where id = p_order for update;
  if not found or not (select private.is_member(o.restaurant_id)) then raise exception 'Order not found' using errcode = 'P0002'; end if;
  update public.delivery_offers set status = 'cancelled', responded_at = now() where order_id = p_order and status in ('queued', 'offered');
end $$;

-- The dispatch page: every order that needs or has a rider, with ONE simple state each.
--   dispatch_state: pending | assigned (offer out) | accepted | picked_up | delivered | failed
create function public.get_dispatch_board(p_restaurant bigint) returns jsonb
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
      'offer', case when t.offer_id is null then null else jsonb_build_object(
          'id', t.offer_id, 'expires_at', t.offer_expires, 'seconds_left', greatest(0, extract(epoch from t.offer_expires - now())::int),
          'eta_minutes', ceil(t.offer_eta / 60.0)::int, 'auto', t.offer_auto) end,
      'queue_count', t.queued,
      'last_outcome', case when t.delivery_status is null and t.offer_id is null and t.queued = 0 then t.last_outcome else null end
    ) order by t.created_at, t.id)
    from (
      select o.id, o.order_status, o.created_at, o.total_amount, o.delivery_zone_name,
             (select count(*) from public.order_items oi where oi.order_id = o.id) as items,
             d.delivery_status, drp.first_name as d_rider,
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

---------------------------------------------------------------- rider: my offers, accept, decline
create function public.get_my_offers() returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  perform private.dispatch_expire();
  -- what a rider needs to decide: where to pick up, how far, the fee. NOT the customer's name, phone or address.
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', f.id, 'order_id', f.order_id, 'expires_at', f.expires_at,
      'seconds_left', greatest(0, extract(epoch from f.expires_at - now())::int),
      'eta_minutes', ceil(f.eta_seconds / 60.0)::int, 'distance_km', round(f.distance_m / 1000.0, 1), 'auto', f.auto,
      'delivery_fee', o.delivery_fee::text,
      'restaurant', jsonb_build_object('name', r.name, 'address', r.address, 'lat', r.lat, 'lng', r.lng)) order by f.id)
    from public.delivery_offers f
    join public.orders o on o.id = f.order_id
    join public.restaurants r on r.id = f.restaurant_id
    where f.rider_id = v_uid and f.status = 'offered'), '[]'::jsonb);
end $$;

create function public.rider_respond_offer(p_offer bigint, p_accept boolean) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); f record; o record;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not exists (select 1 from public.profiles where id = v_uid and role = 'rider' and is_active) then
    raise exception 'Only riders can do this' using errcode = '42501';
  end if;
  if p_offer is null or p_accept is null then raise exception 'offer and answer are required' using errcode = '22023'; end if;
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

  select id, order_status into o from public.orders where id = f.order_id for update;
  if o.order_status not in ('confirmed', 'preparing', 'ready_for_delivery') or exists (select 1 from public.deliveries where order_id = f.order_id) then
    raise exception 'This order no longer needs a rider' using errcode = '55000';
  end if;
  update public.delivery_offers set status = 'accepted', responded_at = now() where id = f.id;       -- first, so the trigger leaves it alone
  insert into public.deliveries (order_id, rider_id) values (f.order_id, v_uid);                     -- trigger: voids the rest, rider -> busy
  return jsonb_build_object('result', 'accepted', 'order_id', f.order_id);
end $$;

---------------------------------------------------------------- customer: a stage, never an identity
create function public.get_order_stage(p_order bigint) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); o record; d record; v_stage text;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  select id, user_id, restaurant_id, order_status into o from public.orders where id = p_order;
  if not found or not (o.user_id = v_uid or (select private.is_member(o.restaurant_id))) then
    raise exception 'Order not found' using errcode = 'P0002';
  end if;
  select delivery_status into d from public.deliveries where order_id = p_order;
  v_stage := case
    when o.order_status in ('pending', 'cancelled', 'rejected') then null
    when d.delivery_status = 'delivered' or o.order_status = 'delivered' then 'delivered'
    when d.delivery_status in ('picked_up', 'out_for_delivery') then 'on_the_way'
    when d.delivery_status = 'assigned' then 'rider_assigned'
    when o.order_status = 'failed' then 'failed'
    else 'finding_rider' end;
  return jsonb_build_object('stage', v_stage);
end $$;

revoke execute on function public.rider_set_status(text, double precision, double precision, real), public.rider_update_presence(double precision, double precision, real),
  public.rider_get_presence(), public.list_nearby_riders(bigint, numeric), public.dispatch_offer(bigint, uuid), public.dispatch_cancel(bigint),
  public.get_dispatch_board(bigint), public.get_my_offers(), public.rider_respond_offer(bigint, boolean), public.get_order_stage(bigint)
  from public, anon;
grant  execute on function public.rider_set_status(text, double precision, double precision, real), public.rider_update_presence(double precision, double precision, real),
  public.rider_get_presence(), public.list_nearby_riders(bigint, numeric), public.dispatch_offer(bigint, uuid), public.dispatch_cancel(bigint),
  public.get_dispatch_board(bigint), public.get_my_offers(), public.rider_respond_offer(bigint, boolean), public.get_order_stage(bigint)
  to authenticated, service_role;
