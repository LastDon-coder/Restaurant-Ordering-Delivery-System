-- Hide restaurant names from the public (part 2: the lockdown).
-- Only a restaurant's own team (owner, manager, staff) and the platform admin can read its name from now on.
-- Apply this AFTER the frontend that no longer reads restaurant names is deployed.
--
-- WHY: Row Level Security decides which ROWS a caller may read. "restaurants_public_read" let anyone read every active
-- restaurant row (including its name), and the public functions below returned names directly. We remove both doors.
-- The customer and rider screens now get only what they need: a customer's cart says "Cart 1 of 2", a rider sees the pickup address.

-- 1. Nobody outside the restaurant's team (or the admin) can read the restaurants table any more.
--    The remaining policies stay: restaurants_own_read (creator or member) and restaurants_admin_all.
drop policy if exists restaurants_public_read on public.restaurants;
revoke select on public.restaurants from anon;
-- (authenticated keeps its column grant, but with no matching policy a customer sees 0 rows.)

-- 2. The public restaurant functions are for the server only now.
revoke execute on function public.list_restaurants(text), public.get_restaurant(text), public.list_restaurant_slugs(),
  public.list_nearby_restaurants(double precision, double precision, numeric, text, smallint, numeric, integer, text)
  from public, anon, authenticated;
grant execute on function public.list_restaurants(text), public.get_restaurant(text), public.list_restaurant_slugs(),
  public.list_nearby_restaurants(double precision, double precision, numeric, text, smallint, numeric, integer, text)
  to service_role;

-- 3. The cart no longer carries the restaurant's name or slug (it keeps id, is_open and status: the app needs them for checkout).
create or replace function public.get_cart(p_restaurant bigint) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_items jsonb; v_sub numeric(12,2); v_count integer; v_fee numeric(10,2) := 0; v_rjson jsonb;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if (select private.user_role()) is distinct from 'customer' then
    raise exception 'Only customers have a cart' using errcode = '42501';
  end if;
  select jsonb_build_object('id', r.id, 'is_open', r.is_open, 'status', r.status), r.base_delivery_fee
    into v_rjson, v_fee
  from public.restaurants r where r.id = p_restaurant and r.status = 'active';
  if not found then raise exception 'Restaurant not found' using errcode = 'P0002'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'id', ci.id, 'food_id', f.id, 'food_name', f.food_name, 'image_url', f.image_url,
           'price', f.price::text, 'quantity', ci.quantity,
           'line_total', (ci.quantity * f.price)::numeric(12,2)::text,
           'is_available', (f.is_available and cat.status = 'active')) order by ci.id), '[]'::jsonb),
         coalesce(sum(ci.quantity * f.price) filter (where f.is_available and cat.status = 'active'), 0),
         coalesce(sum(ci.quantity) filter (where f.is_available and cat.status = 'active'), 0)
    into v_items, v_sub, v_count
  from public.carts c
  join public.cart_items ci on ci.cart_id = c.id
  join public.food_items f on f.id = ci.food_id
  join public.categories cat on cat.id = f.category_id
  where c.user_id = v_uid and c.restaurant_id = p_restaurant;

  if v_sub = 0 then v_fee := 0; end if;
  return jsonb_build_object('items', v_items, 'restaurant', v_rjson, 'summary', jsonb_build_object(
    'subtotal', v_sub::text, 'delivery_fee', v_fee::text, 'discount', '0.00',
    'total', (v_sub + v_fee)::numeric(12,2)::text, 'item_count', v_count));
end $$;

-- 4. Riders see where to pick up, not who it is (no name, no restaurant phone).
create or replace function public.get_my_deliveries() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if (select private.user_role()) is distinct from 'rider' then
    raise exception 'Only riders have deliveries' using errcode = '42501';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'order_id', o.id, 'delivery_status', d.delivery_status, 'order_status', o.order_status,
      'assigned_at', d.assigned_at, 'total_amount', o.total_amount::text,
      'delivery_fee', o.delivery_fee::text, 'zone_name', o.delivery_zone_name,
      'payment_method', p.payment_method, 'payment_status', p.payment_status,
      'restaurant', jsonb_build_object('address', r.address),
      'address', jsonb_build_object('street_address', o.delivery_street_address, 'city', o.delivery_city,
                                    'state', o.delivery_state, 'landmark', o.delivery_landmark),
      'customer', jsonb_build_object('name', cu.first_name || ' ' || cu.last_name, 'phone', cu.phone),
      'items', (select coalesce(jsonb_agg(jsonb_build_object('food_name', oi.food_name, 'quantity', oi.quantity) order by oi.id), '[]'::jsonb)
                from public.order_items oi where oi.order_id = o.id)
    ) order by d.assigned_at desc)
    from public.deliveries d
    join public.orders o on o.id = d.order_id
    join public.restaurants r on r.id = o.restaurant_id
    join public.payments p on p.order_id = o.id
    join public.profiles cu on cu.id = o.user_id
    where d.rider_id = v_uid and d.delivery_status in ('assigned', 'picked_up')
  ), '[]'::jsonb);
end $$;

create or replace function public.get_my_offers() returns jsonb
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
      'restaurant', jsonb_build_object('address', r.address, 'lat', r.lat, 'lng', r.lng)) order by f.id)
    from public.delivery_offers f
    join public.orders o on o.id = f.order_id
    join public.restaurants r on r.id = f.restaurant_id
    where f.rider_id = v_uid and f.status = 'offered'), '[]'::jsonb);
end $$;
