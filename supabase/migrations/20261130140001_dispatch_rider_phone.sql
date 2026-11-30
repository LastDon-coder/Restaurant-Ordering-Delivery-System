-- Restaurant team members may see the phone number of the rider who has ACCEPTED one of their orders (so they can call
-- about a pickup). Riders who were only offered the job, and riders with no job for this restaurant, stay private.
-- Customers never receive it: get_order_stage and the customer order queries do not include it.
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
      'rider_phone', t.d_phone,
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
