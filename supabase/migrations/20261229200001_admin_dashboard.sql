-- Admin dashboard numbers (read-only, platform admin only).
-- WHY one function: the dashboard needs ~15 small counts. One round trip, all computed on the server, and the
-- admin check is done once up front. SECURITY DEFINER + search_path '' like every other admin function; nothing is changed.
create or replace function public.admin_dashboard(p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_days integer;
  v_prev_from date;
  v_prev_to date;
  v jsonb;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not (select private.is_admin()) then raise exception 'Only a platform admin can see this' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_from > p_to then
    raise exception 'Choose a valid date range (from must not be after to)' using errcode = '22023';
  end if;
  if p_to - p_from > 366 then raise exception 'A report can cover at most 366 days' using errcode = '22023'; end if;

  v_days := (p_to - p_from) + 1;
  v_prev_to := p_from - 1;
  v_prev_from := v_prev_to - (v_days - 1);

  select jsonb_build_object(
    'orders', (select count(*) from public.orders o
               where (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'orders_prev', (select count(*) from public.orders o
               where (o.created_at at time zone 'Africa/Lagos')::date between v_prev_from and v_prev_to),
    'by_status', coalesce((select jsonb_object_agg(s.order_status, s.n) from (
                  select o.order_status, count(*) as n from public.orders o
                  where (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to
                  group by o.order_status) s), '{}'::jsonb),
    'revenue', (select coalesce(sum(l.gross), 0) from public.order_ledger l
                where l.status = 'earned' and (l.earned_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'revenue_prev', (select coalesce(sum(l.gross), 0) from public.order_ledger l
                where l.status = 'earned' and (l.earned_at at time zone 'Africa/Lagos')::date between v_prev_from and v_prev_to),
    'avg_order_value', (select coalesce(round(avg(o.total_amount), 0), 0) from public.orders o
                where o.order_status = 'delivered'
                  and (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'customers', (select count(*) from public.profiles where role = 'customer'),
    'new_customers', (select count(*) from public.profiles
                where role = 'customer' and (created_at at time zone 'Africa/Lagos')::date between p_from and p_to),
    'restaurants_total', (select count(*) from public.restaurants),
    'restaurants_active', (select count(*) from public.restaurants where status = 'active'),
    'restaurants_open', (select count(*) from public.restaurants where status = 'active' and is_open),
    'riders_online', (select count(*) from public.rider_presence where status <> 'offline'),
    'riders_on_delivery', (select count(*) from public.rider_presence where status = 'on_delivery'),
    'rating_avg', (select round(avg(rating)::numeric, 1) from public.food_reviews where status = 'approved'),
    'rating_count', (select count(*) from public.food_reviews where status = 'approved'),
    'refunds_open', (select count(*) from public.refund_requests where status = 'open'),
    'refunds_open_amount', (select coalesce(sum(o.total_amount), 0) from public.refund_requests r
                join public.orders o on o.id = r.order_id where r.status = 'open'),
    'top_restaurants', coalesce((select jsonb_agg(t.row order by t.n desc, t.gross desc) from (
        select count(*) as n, coalesce(sum(o.total_amount) filter (where o.order_status = 'delivered'), 0) as gross,
               jsonb_build_object('name', r.name, 'orders', count(*),
                 'revenue', coalesce(sum(o.total_amount) filter (where o.order_status = 'delivered'), 0)) as row
        from public.orders o join public.restaurants r on r.id = o.restaurant_id
        where (o.created_at at time zone 'Africa/Lagos')::date between p_from and p_to
        group by r.id, r.name order by count(*) desc, 2 desc limit 5) t), '[]'::jsonb),
    'recent', coalesce((select jsonb_agg(a.row order by a.at desc) from (
        (select o.created_at as at, jsonb_build_object('kind', 'order', 'text',
            'New order #' || o.id || ' placed', 'amount', o.total_amount, 'at', o.created_at) as row
         from public.orders o order by o.created_at desc limit 4)
        union all
        (select r.created_at, jsonb_build_object('kind', 'refund', 'text',
            'Refund requested on order #' || r.order_id, 'at', r.created_at)
         from public.refund_requests r order by r.created_at desc limit 3)
        union all
        (select p.created_at, jsonb_build_object('kind', 'signup', 'text', 'New customer signed up', 'at', p.created_at)
         from public.profiles p where p.role = 'customer' order by p.created_at desc limit 3)
        order by 1 desc limit 8) a), '[]'::jsonb)
  ) into v;
  return v;
end $$;

revoke execute on function public.admin_dashboard(date, date) from public, anon;
grant execute on function public.admin_dashboard(date, date) to authenticated, service_role;
