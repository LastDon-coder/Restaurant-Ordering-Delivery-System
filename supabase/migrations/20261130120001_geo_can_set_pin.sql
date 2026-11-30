-- The geo Edge Function asks this BEFORE it spends a (paid) Google call: may this user set this restaurant's pin?
-- Same rule as geo_save_restaurant_location: an active admin, or an active owner/manager of that restaurant.
create function public.geo_can_set_pin(p_user uuid, p_restaurant bigint) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.profiles where id = p_user and role = 'admin' and is_active)
      or exists (select 1 from public.restaurant_members m join public.profiles pr on pr.id = m.user_id
                 where m.restaurant_id = p_restaurant and m.user_id = p_user and m.member_role in ('owner', 'manager') and pr.is_active)
$$;
revoke execute on function public.geo_can_set_pin(uuid, bigint) from public, anon, authenticated;
grant  execute on function public.geo_can_set_pin(uuid, bigint) to service_role;
