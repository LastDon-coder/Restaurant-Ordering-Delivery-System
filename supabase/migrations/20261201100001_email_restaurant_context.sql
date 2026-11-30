-- Version 2, Phase 8: order emails carry the restaurant they are about (name, slug, address, phone), so the sender name,
-- subject and body can say which restaurant it is. Staff recipients were already limited to that restaurant's team (Phase 2).
-- Emails already waiting in the outbox have no restaurant fields; the sender falls back to the platform name for those.
create or replace function private.notif_payload(p_order bigint) returns jsonb
language sql stable security definer set search_path = '' as $$
  select jsonb_build_object(
    'order_id', o.id, 'subtotal', o.subtotal, 'delivery_fee', o.delivery_fee, 'total', o.total_amount,
    'zone', o.delivery_zone_name,
    'address', concat_ws(', ', o.delivery_street_address, o.delivery_city, o.delivery_state, nullif(o.delivery_landmark, '')),
    'payment_method', p.payment_method, 'customer_first_name', c.first_name, 'customer_phone', c.phone,
    'restaurant_name', r.name, 'restaurant_slug', r.slug, 'restaurant_address', r.address, 'restaurant_phone', r.phone,
    'items', coalesce((select jsonb_agg(jsonb_build_object('name', i.food_name, 'quantity', i.quantity, 'price', i.price) order by i.food_name)
                       from public.order_items i where i.order_id = o.id), '[]'::jsonb))
  from public.orders o
  left join public.payments p on p.order_id = o.id
  left join public.profiles c on c.id = o.user_id
  left join public.restaurants r on r.id = o.restaurant_id
  where o.id = p_order
$$;
