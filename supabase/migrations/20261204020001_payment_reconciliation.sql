-- Payment reconciliation (audit item 3.8): one admin-only, read-only report of online payments that need a human look.
-- WHY a function and not a view: a view would run with the creator's rights and could leak money rows to other roles;
-- this function checks private.is_admin() first, like every other admin_* function. Nothing is changed by it.
create or replace function public.admin_payment_reconciliation(p_days integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_days integer := least(greatest(coalesce(p_days, 30), 1), 365);
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if not (select private.is_admin()) then raise exception 'Only a platform admin can see this' using errcode = '42501'; end if;

  return coalesce((
    select jsonb_agg(x.row order by x.created_at desc)
    from (
      select p.created_at,
        jsonb_build_object(
          'issue', case
            when p.payment_status = 'paid' and p.amount <> o.total_amount then 'amount_mismatch'
            when p.payment_status = 'paid' and o.order_status in ('cancelled', 'rejected', 'failed') then 'paid_order_closed'
            when p.payment_status = 'pending' and p.created_at < now() - interval '1 hour'
                 and o.order_status not in ('cancelled', 'rejected', 'failed') then 'stale_pending'
            when (select count(*) from public.payment_attempts a where a.payment_id = p.id) > 1
                 and p.payment_status = 'paid' then 'multiple_attempts'
          end,
          'payment_id', p.id, 'order_id', p.order_id, 'restaurant_id', o.restaurant_id,
          'reference', p.transaction_reference, 'payment_status', p.payment_status, 'order_status', o.order_status,
          'paid_amount', p.amount, 'order_total', o.total_amount, 'created_at', p.created_at, 'paid_at', p.paid_at,
          'attempts', (select count(*) from public.payment_attempts a where a.payment_id = p.id)) as row
      from public.payments p
      join public.orders o on o.id = p.order_id
      where p.payment_method::text <> 'cash_on_delivery'
        and p.created_at >= now() - make_interval(days => v_days)
        and (
          (p.payment_status = 'paid' and p.amount <> o.total_amount)
          or (p.payment_status = 'paid' and o.order_status in ('cancelled', 'rejected', 'failed'))
          or (p.payment_status = 'pending' and p.created_at < now() - interval '1 hour'
              and o.order_status not in ('cancelled', 'rejected', 'failed'))
          or (p.payment_status = 'paid' and (select count(*) from public.payment_attempts a where a.payment_id = p.id) > 1)
        )
    ) x), '[]'::jsonb);
end $$;

revoke execute on function public.admin_payment_reconciliation(integer) from public, anon;
grant execute on function public.admin_payment_reconciliation(integer) to authenticated, service_role;
