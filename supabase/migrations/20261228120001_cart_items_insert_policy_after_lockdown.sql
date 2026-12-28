-- Follow-up to 20261228100001 (hide restaurant names). The cart_items insert policy joined public.restaurants, which customers
-- can no longer read, so adding food to a cart was refused (42501). It now asks private.restaurant_is_active() instead.
drop policy cart_items_insert on public.cart_items;
create policy cart_items_insert on public.cart_items for insert to authenticated
  with check ((select private.user_role()) = 'customer'
              and exists (select 1
                          from public.carts c
                          join public.food_items f on f.id = cart_items.food_id and f.restaurant_id = c.restaurant_id
                          join public.categories cat on cat.id = f.category_id
                          where c.id = cart_items.cart_id and c.user_id = (select auth.uid())
                            and f.is_available and cat.status = 'active'
                            and (select private.restaurant_is_active(f.restaurant_id))));
