-- Phase 7: live rider tracking. ONE latest point per delivery (not a trail), and only while the order is out for delivery.
-- PRIVACY RULES built into the database, not the UI:
--   * only the rider assigned to the delivery can write a point, and only while it is picked up / out for delivery;
--   * the point is deleted the moment the delivery ends (delivered, failed) or the rider is changed;
--   * anything older than 24 hours is purged hourly as a safety net (pg_cron);
--   * who can read it: that rider, the customer who placed the order, the restaurant's team and the platform admin. Nobody else.

create table public.delivery_locations (
  delivery_id bigint           primary key references public.deliveries (id) on delete cascade,
  order_id    bigint           not null references public.orders (id) on delete cascade,
  rider_id    uuid             not null references public.profiles (id) on delete cascade,
  lat         double precision not null check (lat between -90 and 90),
  lng         double precision not null check (lng between -180 and 180),
  accuracy_m  real             check (accuracy_m is null or (accuracy_m >= 0 and accuracy_m < 1000000)),
  updated_at  timestamptz      not null default now()
);
create index idx_delivery_locations_order on public.delivery_locations (order_id);
create index idx_delivery_locations_rider on public.delivery_locations (rider_id);
create index idx_delivery_locations_updated on public.delivery_locations (updated_at);

-- "May this person follow this order?" (customer who placed it, the restaurant's team, the admin). Used by the read policy.
create function private.can_track_order(p_order bigint) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.orders o
                 where o.id = p_order and (o.user_id = (select auth.uid()) or private.is_member(o.restaurant_id)))
$$;
revoke execute on function private.can_track_order(bigint) from public, anon;
grant execute on function private.can_track_order(bigint) to authenticated, service_role;

alter table public.delivery_locations enable row level security;
create policy delivery_locations_select on public.delivery_locations for select to authenticated
  using (rider_id = (select auth.uid()) or (select private.can_track_order(order_id)));
revoke all on public.delivery_locations from public, anon, authenticated;
grant select on public.delivery_locations to authenticated;      -- reads only; every write goes through update_rider_location()
grant all on public.delivery_locations to service_role;

-- The assigned rider reports where they are. Returns true if stored, false if ignored because the last point was under 3 s ago.
create function public.update_rider_location(p_order bigint, p_lat double precision, p_lng double precision, p_accuracy real default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); d record;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_lat is null or p_lng is null or p_lat <> p_lat or p_lng <> p_lng            -- (x <> x is true only for NaN)
     or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Latitude must be -90 to 90 and longitude -180 to 180' using errcode = '22023';
  end if;
  if p_accuracy is not null and (p_accuracy <> p_accuracy or p_accuracy < 0 or p_accuracy >= 1000000) then p_accuracy := null; end if;

  select dl.id, dl.rider_id, dl.delivery_status, o.order_status into d
  from public.deliveries dl join public.orders o on o.id = dl.order_id where dl.order_id = p_order;
  -- Not your delivery (or no such order): the order does not exist as far as you are concerned.
  if not found or d.rider_id is distinct from v_uid then raise exception 'Delivery not found' using errcode = 'P0002'; end if;
  if d.delivery_status not in ('picked_up', 'out_for_delivery') or d.order_status <> 'out_for_delivery' then
    raise exception 'Location can only be shared while the order is out for delivery' using errcode = '55000';
  end if;

  insert into public.delivery_locations as l (delivery_id, order_id, rider_id, lat, lng, accuracy_m, updated_at)
  values (d.id, p_order, v_uid, p_lat, p_lng, p_accuracy, now())
  on conflict (delivery_id) do update
    set lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, updated_at = now()
    where l.updated_at < now() - interval '3 seconds';                              -- throttle: ignore spam, keep the older point
  return found;
end $$;
revoke execute on function public.update_rider_location(bigint, double precision, double precision, real) from public, anon;
grant execute on function public.update_rider_location(bigint, double precision, double precision, real) to authenticated, service_role;

-- The point disappears the moment it is no longer needed.
create function private.trg_clear_location() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.delivery_status in ('delivered', 'failed') or new.rider_id is distinct from old.rider_id then
    delete from public.delivery_locations where delivery_id = new.id;
  end if;
  return null;
end $$;
create trigger trg_deliveries_clear_location after update of delivery_status, rider_id on public.deliveries
  for each row execute function private.trg_clear_location();
revoke execute on function private.trg_clear_location() from public, anon, authenticated;

-- Safety net: anything older than 24 hours (e.g. a rider's phone died mid-delivery) is removed. Returns how many rows went.
create function private.purge_old_locations() returns integer
language plpgsql security definer set search_path = '' as $$
declare n integer;
begin
  delete from public.delivery_locations where updated_at < now() - interval '24 hours';
  get diagnostics n = row_count;
  return n;
end $$;
revoke execute on function private.purge_old_locations() from public, anon, authenticated;

select cron.schedule('purge-rider-locations', '17 * * * *', $$select private.purge_old_locations()$$);

-- Stream the point to the customer's / team's open pages (Realtime applies the read policy above to every subscriber).
alter publication supabase_realtime add table public.delivery_locations;
