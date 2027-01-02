-- Restaurant dashboard numbers (read-only). Any member of the restaurant's team (or the platform admin) may call it.
-- Money figures (revenue, balance, payouts, dish revenue) are returned only to the owner or manager; for kitchen staff
-- they come back as null, so the screen can simply hide them. The check happens here, not in the UI.
create or replace function public.restaurant_dashboard(p_restaurant bigint, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_money boolean;
  v_days integer;
  v_prev_from date;
  v_prev_to date;
  v jsonb;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_restaurant is null or not (select private.is_admin() or private.is_member(p_restaurant)) then
    raise exception 'You are not on this restaurant''s team' using errcode = '42501';
  end if;
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range (from must not be after to)' using errcode = '22023';
  end if;
  if p_to - p_from > 366 then raise exception 'A report can cover at most 366 days' using errcode = '22023'; end if;

  v_money := (select private.is_admin() or private.can_manage(p_restaurant));
  v_days := (p_to - p_from) + 1;
  v_prev_to := p_from - 1;
  v_prev_from := v_prev_to - (v_days - 1);

  select jsonb_build_object(
    'can_see_money', v_money,
    'orders', (select count(*) from public.orders o where o.restaurant_id = p_restaurant
               and (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'orders_prev', (select count(*) from public.orders o where o.restaurant_id = p_restaurant
               and (o.created_at at time zone 'Africa/Lagos')::date between v_prev_from and v_prev_to),
    'by_status', coalesce((select jsonb_object_agg(s.order_status, s.n) from (
                  select o.order_status, count(*) as n from public.orders o
                  where o.restaurant_id = p_restaurant
                    and (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to
                  group by o.order_status) s), '{}'::jsonb),
    'open_orders', (select count(*) from public.orders o where o.restaurant_id = p_restaurant
               and o.order_status in ('pending', 'confirmed', 'preparing', 'ready_for_delivery', 'out_for_delivery')),
    'avg_order_value', (select coalesce(round(avg(o.total_amount), 0), 0) from public.orders o
               where o.restaurant_id = p_restaurant and o.order_status = 'delivered'
                 and (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'rating_avg', (select round(avg(fr.rating)::numeric, 1) from public.food_reviews fr
               join public.food_items f on f.id = fr.food_id
               where f.restaurant_id = p_restaurant and fr.status = 'approved'),
    'rating_count', (select count(*) from public.food_reviews fr
               join public.food_items f on f.id = fr.food_id
               where f.restaurant_id = p_restaurant and fr.status = 'approved'),
    'revenue', case when v_money then (select coalesce(sum(l.gross), 0) from public.order_ledger l
               where l.restaurant_id = p_restaurant and l.status = 'earned'
                 and (l.earned_at at time zone 'Africa/Lagos')::date between p_from and p_to) end,
    'revenue_prev', case when v_money then (select coalesce(sum(l.gross), 0) from public.order_ledger l
               where l.restaurant_id = p_restaurant and l.status = 'earned'
                 and (l.earned_at at time zone 'Africa/Lagos')::date between v_prev_from and v_prev_to) end,
    'balance', case when v_money then (select private.restaurant_balance(p_restaurant)) end,
    'last_payout', case when v_money then (select jsonb_build_object('amount', p.amount, 'at', p.created_at)
               from public.payouts p where p.restaurant_id = p_restaurant and p.direction = 'to_restaurant'
                 and p.voided_at is null order by p.created_at desc limit 1) end,
    'recent_orders', coalesce((select jsonb_agg(x.row order by x.at desc) from (
        select o.created_at as at, jsonb_build_object('id', o.id, 'total', o.total_amount, 'status', o.order_status,
            'items', (select coalesce(sum(oi.quantity), 0) from public.order_items oi where oi.order_id = o.id),
            'at', o.created_at) as row
        from public.orders o where o.restaurant_id = p_restaurant order by o.created_at desc limit 5) x), '[]'::jsonb),
    'top_items', coalesce((select jsonb_agg(t.row order by t.qty desc, t.name) from (
        select oi.food_name as name, sum(oi.quantity) as qty,
               jsonb_build_object('name', oi.food_name, 'quantity', sum(oi.quantity),
                 'revenue', case when v_money then sum(oi.subtotal) end,
                 'image_url', (array_agg(f.image_url))[1]) as row
        from public.order_items oi
        join public.orders o on o.id = oi.order_id
        left join public.food_items f on f.id = oi.food_id
        where o.restaurant_id = p_restaurant and o.order_status = 'delivered'
          and (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to
        group by oi.food_name order by sum(oi.quantity) desc, oi.food_name limit 5) t), '[]'::jsonb)
  ) into v;
  return v;
end $$;

revoke execute on function public.restaurant_dashboard(bigint, date, date) from public, anon;
grant execute on function public.restaurant_dashboard(bigint, date, date) to authenticated, service_role;
