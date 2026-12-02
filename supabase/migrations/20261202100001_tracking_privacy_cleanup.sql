-- Audit of phases 6-7 (Dec 2026).
-- 1. delivery_locations no longer stores the rider's id. Customers can read (and Realtime streams) these rows, and the id
--    would let a customer recognise the same rider across orders. The rider is already known through deliveries.rider_id,
--    which customers cannot read.
-- 2. The point is also deleted when the ORDER leaves "out for delivery" (cancelled, failed, delivered...), not only when the
--    delivery row changes. Before, a cancelled order could leave a point behind until the 24-hour purge.

drop policy if exists delivery_locations_select on public.delivery_locations;
alter table public.delivery_locations drop column rider_id;             -- also drops idx_delivery_locations_rider

-- "Is this person the rider of this delivery?" (security definer so the policy does not depend on deliveries' own RLS)
create function private.is_delivery_rider(p_delivery bigint) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.deliveries d where d.id = p_delivery and d.rider_id = (select auth.uid()))
$$;
revoke execute on function private.is_delivery_rider(bigint) from public, anon;
grant execute on function private.is_delivery_rider(bigint) to authenticated, service_role;

create policy delivery_locations_select on public.delivery_locations for select to authenticated
  using ((select private.is_delivery_rider(delivery_id)) or (select private.can_track_order(order_id)));

create or replace function public.update_rider_location(p_order bigint, p_lat double precision, p_lng double precision, p_accuracy real default null)
returns boolean language plpgsql security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid()); d record;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_lat is null or p_lng is null or p_lat <> p_lat or p_lng <> p_lng
     or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Latitude must be -90 to 90 and longitude -180 to 180' using errcode = '22023';
  end if;
  if p_accuracy is not null and (p_accuracy <> p_accuracy or p_accuracy < 0 or p_accuracy >= 1000000) then p_accuracy := null; end if;

  select dl.id, dl.rider_id, dl.delivery_status, o.order_status into d
  from public.deliveries dl join public.orders o on o.id = dl.order_id where dl.order_id = p_order;
  if not found or d.rider_id is distinct from v_uid then raise exception 'Delivery not found' using errcode = 'P0002'; end if;
  if d.delivery_status not in ('picked_up', 'out_for_delivery') or d.order_status <> 'out_for_delivery' then
    raise exception 'Location can only be shared while the order is out for delivery' using errcode = '55000';
  end if;

  insert into public.delivery_locations as l (delivery_id, order_id, lat, lng, accuracy_m, updated_at)
  values (d.id, p_order, p_lat, p_lng, p_accuracy, now())
  on conflict (delivery_id) do update
    set lat = excluded.lat, lng = excluded.lng, accuracy_m = excluded.accuracy_m, updated_at = now()
    where l.updated_at < now() - interval '3 seconds';
  return found;
end $$;

create function private.trg_order_clear_location() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.order_status is distinct from 'out_for_delivery' then
    delete from public.delivery_locations where order_id = new.id;
  end if;
  return null;
end $$;
create trigger trg_orders_clear_location after update of order_status on public.orders
  for each row when (old.order_status is distinct from new.order_status) execute function private.trg_order_clear_location();
revoke execute on function private.trg_order_clear_location() from public, anon, authenticated;
