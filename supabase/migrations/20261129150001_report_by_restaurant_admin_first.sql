-- Audit fix: a non-admin asking for the by-restaurant report got 22023 ('Choose a restaurant') instead of 42501 (forbidden)
-- because the generic report check ran first. The admin check now comes first. Body otherwise identical to the split-payments version.
create or replace function public.report_by_restaurant(p_from date, p_to date) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not (select private.is_admin()) then
    raise exception 'Only a platform admin can compare restaurants' using errcode = '42501';
  end if;
  perform private.report_check(null, p_from, p_to);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
        'restaurant_id', r.id, 'name', r.name, 'status', r.status,
        'commission_percent', r.commission_percent, 'delivery_commission_percent', r.delivery_commission_percent,
        'orders', coalesce(s.orders, 0), 'gross', coalesce(s.gross, 0),
        'commission', coalesce(s.commission, 0), 'delivery_commission', coalesce(s.delivery_commission, 0),
        'platform_income', coalesce(s.platform_income, 0), 'restaurant_share', coalesce(s.restaurant_share, 0),
        'balance', coalesce(s.balance, 0)) order by coalesce(s.gross, 0) desc, r.id)
    from public.restaurants r
    left join (
      select restaurant_id, count(*) as orders, sum(gross) as gross, sum(commission) as commission,
             sum(delivery_commission) as delivery_commission, sum(platform_income) as platform_income,
             sum(restaurant_share) as restaurant_share,
             coalesce(sum(restaurant_share) filter (where payment_method = 'online' and settlement = 'platform'), 0)
               - coalesce(sum(platform_income) filter (where payment_method = 'cash_on_delivery'), 0) as balance
      from public.order_ledger
      where status = 'earned' and (earned_at at time zone 'Africa/Lagos')::date between p_from and p_to
      group by restaurant_id
    ) s on s.restaurant_id = r.id
    where r.status in ('active', 'suspended')), '[]'::jsonb);
end $$;
