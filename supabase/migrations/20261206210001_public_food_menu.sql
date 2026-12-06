-- Public food menu (part 1 of 2, ADDITIVE: nothing the live site uses is removed here).
-- Product decision (6 Dec 2026): the public never sees a restaurant's name. Customers browse FOOD from every restaurant
-- and search by category. Only a restaurant's own owner, managers and staff (and the platform admin) see its name.
--
-- WHY a helper function: the "public can read food" policies used to look inside the restaurants table. In part 2 we
-- take away the public's right to read that table, and a policy runs with the CALLER's rights, so those policies would
-- start returning nothing. A SECURITY DEFINER helper answers only "is this restaurant active?" and leaks nothing else.
create or replace function private.restaurant_is_active(p_restaurant bigint)
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.restaurants r where r.id = p_restaurant and r.status = 'active') $$;
revoke all on function private.restaurant_is_active(bigint) from public;
grant execute on function private.restaurant_is_active(bigint) to anon, authenticated, service_role;

drop policy if exists food_public_read on public.food_items;
create policy food_public_read on public.food_items for select to anon, authenticated
  using (is_available
         and exists (select 1 from public.categories c where c.id = food_items.category_id and c.status = 'active')
         and private.restaurant_is_active(restaurant_id));

drop policy if exists categories_public_read on public.categories;
create policy categories_public_read on public.categories for select to anon, authenticated
  using (status = 'active' and private.restaurant_is_active(restaurant_id));

drop policy if exists zones_read_active on public.delivery_zones;
create policy zones_read_active on public.delivery_zones for select to authenticated
  using (is_active and private.restaurant_is_active(restaurant_id));

-- Category list for the search chips. Categories from different restaurants that share a name ("Rice", "rice ") are ONE chip.
create or replace function public.list_public_categories()
returns jsonb language sql stable security definer set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('name', t.label, 'count', t.n) order by t.n desc, t.label), '[]'::jsonb)
  from (
    select min(c.category_name) as label, count(*) as n
    from public.food_items f
    join public.categories c on c.id = f.category_id and c.status = 'active'
    join public.restaurants r on r.id = f.restaurant_id and r.status = 'active'
    where f.is_available
    group by lower(btrim(c.category_name))
  ) t
$$;

-- The public menu: food only. No restaurant id, name, slug, address or exact distance is ever returned.
-- Distance (only when the visitor shares a location) is rounded to the nearest 0.5 km so a restaurant cannot be located
-- by comparing many exact distances.
create or replace function public.list_public_foods(
  p_search text default null, p_category text default null,
  p_lat double precision default null, p_lng double precision default null, p_radius_km numeric default null,
  p_sort text default 'newest', p_limit integer default 24, p_offset integer default 0)
returns jsonb language plpgsql stable security definer set search_path = ''
as $$
declare
  v_search text := nullif(btrim(coalesce(p_search, '')), '');
  v_cat text := nullif(lower(btrim(coalesce(p_category, ''))), '');
  v_pat text; v_has_loc boolean := p_lat is not null or p_lng is not null;
  v_rows jsonb; v_more boolean;
begin
  if v_search is not null and char_length(v_search) > 60 then raise exception 'Search is too long' using errcode = '22023'; end if;
  if v_cat is not null and char_length(v_cat) > 60 then raise exception 'Category is too long' using errcode = '22023'; end if;
  if p_sort not in ('newest', 'price_asc', 'price_desc', 'nearest') then raise exception 'Unknown sort' using errcode = '22023'; end if;
  if p_limit is null or p_limit < 1 or p_limit > 60 then raise exception 'limit must be 1 to 60' using errcode = '22023'; end if;
  if p_offset is null or p_offset < 0 or p_offset > 10000 then raise exception 'offset is out of range' using errcode = '22023'; end if;
  if v_has_loc then
    if p_lat is null or p_lng is null or p_lat in ('NaN', 'Infinity', '-Infinity') or p_lng in ('NaN', 'Infinity', '-Infinity')
       or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
      raise exception 'Invalid location' using errcode = '22023';
    end if;
    if p_radius_km is not null and (p_radius_km < 1 or p_radius_km > 50) then raise exception 'radius must be 1 to 50 km' using errcode = '22023'; end if;
  elsif p_sort = 'nearest' or p_radius_km is not null then
    raise exception 'A location is needed for distance' using errcode = '22023';
  end if;
  v_pat := case when v_search is null then null
                else '%' || replace(replace(replace(v_search, '\', '\\'), '%', '\%'), '_', '\_') || '%' end;

  with base as (
    select f.id, f.food_name, f.description, f.price, f.image_url, c.category_name, r.is_open,
      case when v_has_loc and r.lat is not null and r.lng is not null then
        6371 * 2 * asin(least(1, sqrt(
          power(sin(radians(r.lat - p_lat) / 2), 2)
          + cos(radians(p_lat)) * cos(radians(r.lat)) * power(sin(radians(r.lng - p_lng) / 2), 2)))) end as km
    from public.food_items f
    join public.categories c on c.id = f.category_id and c.status = 'active'
    join public.restaurants r on r.id = f.restaurant_id and r.status = 'active'
    where f.is_available
      and (v_pat is null or f.food_name ilike v_pat or coalesce(f.description, '') ilike v_pat or c.category_name ilike v_pat)
      and (v_cat is null or lower(btrim(c.category_name)) = v_cat)
  ), picked as (
    select base.*, row_number() over (order by
      case when p_sort = 'nearest' then km end asc nulls last,
      case when p_sort = 'price_asc' then price end asc,
      case when p_sort = 'price_desc' then price end desc,
      id desc) as rn
    from base
    where p_radius_km is null or (km is not null and km <= p_radius_km)
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', id, 'food_name', food_name, 'description', description, 'price', price, 'image_url', image_url,
           'category', category_name, 'orderable', is_open,
           'distance_km', case when km is null then null else round((km * 2)::numeric) / 2 end) order by rn)
           filter (where rn > p_offset and rn <= p_offset + p_limit), '[]'::jsonb),
         coalesce(bool_or(rn > p_offset + p_limit), false)
    into v_rows, v_more
  from picked;
  return jsonb_build_object('items', v_rows, 'has_more', v_more);
end $$;

revoke execute on function public.list_public_categories() from public;
revoke execute on function public.list_public_foods(text, text, double precision, double precision, numeric, text, integer, integer) from public;
grant execute on function public.list_public_categories() to anon, authenticated, service_role;
grant execute on function public.list_public_foods(text, text, double precision, double precision, numeric, text, integer, integer) to anon, authenticated, service_role;
