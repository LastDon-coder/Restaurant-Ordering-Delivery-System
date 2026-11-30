-- Restaurants no longer read riders' profiles (phone, last name). They use the dispatch functions, which return first name,
-- status and distance only. The admin still sees every profile; a rider still sees their own.
drop policy profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated
  using (id = (select auth.uid())
         or (select private.is_admin())
         or exists (select 1 from public.orders o where o.user_id = profiles.id and private.is_member(o.restaurant_id))
         or exists (select 1 from public.restaurant_members m where m.user_id = profiles.id and private.can_manage(m.restaurant_id)));
