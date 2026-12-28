-- Follow-up to 20261228100001 (hide restaurant names). add_to_cart runs with the CUSTOMER's rights and checked the restaurant
-- by reading public.restaurants, which customers can no longer read, so every add-to-cart failed with "Food item not found".
-- It now asks the SECURITY DEFINER helper private.restaurant_is_active() instead (same helper the food policies use).
create or replace function public.add_to_cart(p_food_id bigint, p_quantity integer default 1)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_uid uuid := (select auth.uid());
  v_cart bigint; v_rest bigint; v_existing integer;
begin
  if v_uid is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if (select private.user_role()) is distinct from 'customer' then
    raise exception 'Only customers have a cart' using errcode = '42501';
  end if;
  if p_food_id is null or p_quantity is null or p_quantity < 1 or p_quantity > 50 then
    raise exception 'Quantity must be between 1 and 50' using errcode = '22023';
  end if;
  select f.restaurant_id into v_rest
  from public.food_items f
  join public.categories c on c.id = f.category_id
  where f.id = p_food_id and f.is_available and c.status = 'active'
    and (select private.restaurant_is_active(f.restaurant_id));
  if v_rest is null then raise exception 'Food item not found or unavailable' using errcode = 'P0002'; end if;

  insert into public.carts (user_id, restaurant_id) values (v_uid, v_rest) on conflict (user_id, restaurant_id) do nothing;
  select id into v_cart from public.carts where user_id = v_uid and restaurant_id = v_rest;

  select quantity into v_existing from public.cart_items where cart_id = v_cart and food_id = p_food_id for update;
  if found and v_existing + p_quantity > 50 then
    raise exception 'You can order at most 50 of one item' using errcode = '22023';
  end if;

  insert into public.cart_items (cart_id, food_id, quantity) values (v_cart, p_food_id, p_quantity)
  on conflict (cart_id, food_id) do update set quantity = public.cart_items.quantity + excluded.quantity;

  return public.get_cart(v_rest);
end $$;
