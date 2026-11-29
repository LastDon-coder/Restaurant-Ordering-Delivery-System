-- Google Maps feature 1 (stage 1 of 3 database steps): where a restaurant is, what it serves, and the "nearby" search.
--
-- DESIGN NOTES
--   * Coordinates are saved ONLY by the server (the `geo` Edge Function geocodes the address the owner picked, using a
--     Google key that never reaches a browser). The owner's browser cannot write lat/lng, so nobody can fake a pin.
--   * The customer's own location is a parameter of the search and is NEVER stored. The database only computes distance.
--   * The delivery-time estimate is prep time + straight-line travel (road factor 1.3 at 25 km/h). No paid Google call is
--     needed to browse. Google Routes is used only to rank riders (stage 2/3).
--   * New restaurant columns are NOT in the column-level SELECT grant, so they are readable only through these functions.

alter table public.restaurants
  add column lat            double precision check (lat between -90 and 90),
  add column lng            double precision check (lng between -180 and 180),
  add column location_label text check (length(location_label) <= 255),            -- the address Google confirmed
  add column prep_minutes   smallint not null default 20 check (prep_minutes between 5 and 180),
  add column price_level    smallint not null default 2 check (price_level between 1 and 4),   -- 1 = ₦ ... 4 = ₦₦₦₦
  add column cuisines       text[] not null default '{}' check (cardinality(cuisines) <= 5),
  add constraint chk_restaurant_pin_pair check ((lat is null) = (lng is null));   -- both or neither
create index idx_restaurants_pin on public.restaurants (lat, lng) where status = 'active' and lat is not null;

-- Great-circle distance in km (haversine). IMMUTABLE so Postgres may inline and cache it.
create function private.distance_km(lat1 double precision, lng1 double precision, lat2 double precision, lng2 double precision)
returns double precision language sql immutable parallel safe set search_path = '' as $$
  select 2 * 6371 * asin(least(1, sqrt(
    power(sin(radians(lat2 - lat1) / 2), 2) +
    cos(radians(lat1)) * cos(radians(lat2)) * power(sin(radians(lng2 - lng1) / 2), 2))))
$$;
revoke execute on function private.distance_km(double precision, double precision, double precision, double precision) from public, anon;
grant  execute on function private.distance_km(double precision, double precision, double precision, double precision) to authenticated, service_role;

-- Simple per-key counters so the Google-backed Edge Function cannot be abused (every Google call costs money).
create table public.geo_usage (
  key    text        not null,
  bucket timestamptz not null,
  n      integer     not null default 0,
  primary key (key, bucket)
);
alter table public.geo_usage enable row level security;      -- no policies, no grants: server only
revoke all on public.geo_usage from public, anon, authenticated;
grant  all on public.geo_usage to service_role;

-- true = this call is allowed. One atomic upsert, so two simultaneous calls cannot both slip under the limit.
create function public.geo_hit(p_key text, p_limit integer, p_window_seconds integer) returns boolean
language plpgsql security definer set search_path = '' as $$
declare v_bucket timestamptz; v_n integer;
begin
  if p_key is null or length(p_key) > 120 or p_limit < 1 or p_window_seconds < 1 then
    raise exception 'bad rate-limit arguments' using errcode = '22023';
  end if;
  v_bucket := to_timestamp(floor(extract(epoch from now()) / p_window_seconds) * p_window_seconds);
  insert into public.geo_usage as u (key, bucket, n) values (p_key, v_bucket, 1)
  on conflict (key, bucket) do update set n = u.n + 1
  returning u.n into v_n;
  return v_n <= p_limit;
end $$;
revoke execute on function public.geo_hit(text, integer, integer) from public, anon, authenticated;
grant  execute on function public.geo_hit(text, integer, integer) to service_role;

select cron.schedule('purge-geo-usage', '23 3 * * *', $$delete from public.geo_usage where bucket < now() - interval '2 days'$$);

-- The Edge Function (service_role) saves the pin it got from Google. It tells us WHO asked, and we re-check that here:
-- an owner/manager of that restaurant, or an admin. A staff member or a stranger is refused.
create function public.geo_save_restaurant_location(p_user uuid, p_restaurant bigint, p_lat double precision, p_lng double precision, p_label text)
returns void language plpgsql security definer set search_path = '' as $$
declare v_label text := nullif(btrim(p_label), '');
begin
  if p_user is null or p_restaurant is null then raise exception 'user and restaurant are required' using errcode = '22023'; end if;
  if p_lat is null or p_lng is null or p_lat in ('NaN', 'Infinity', '-Infinity') or p_lng in ('NaN', 'Infinity', '-Infinity')
     or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'Invalid coordinates' using errcode = '22023';
  end if;
  if v_label is not null and length(v_label) > 255 then v_label := left(v_label, 255); end if;
  if not (
       exists (select 1 from public.profiles where id = p_user and role = 'admin' and is_active)
    or exists (select 1 from public.restaurant_members m join public.profiles pr on pr.id = m.user_id
               where m.restaurant_id = p_restaurant and m.user_id = p_user and m.member_role in ('owner', 'manager') and pr.is_active)
  ) then
    raise exception 'Only the restaurant''s owner or manager can set its location' using errcode = '42501';
  end if;
  update public.restaurants set lat = p_lat, lng = p_lng, location_label = v_label where id = p_restaurant;
  if not found then raise exception 'Restaurant not found' using errcode = 'P0002'; end if;
end $$;
revoke execute on function public.geo_save_restaurant_location(uuid, bigint, double precision, double precision, text) from public, anon, authenticated;
grant  execute on function public.geo_save_restaurant_location(uuid, bigint, double precision, double precision, text) to service_role;

-- What the settings page needs (team members read; the pin shows on a map for them).
create function public.get_restaurant_listing(p_restaurant bigint) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_restaurant is null or not (select private.is_member(p_restaurant)) then
    raise exception 'Restaurant not found' using errcode = 'P0002';
  end if;
  select jsonb_build_object('lat', lat, 'lng', lng, 'location_label', location_label, 'prep_minutes', prep_minutes,
                            'price_level', price_level, 'cuisines', to_jsonb(cuisines))
    into v from public.restaurants where id = p_restaurant;
  if v is null then raise exception 'Restaurant not found' using errcode = 'P0002'; end if;
  return v;
end $$;

-- Owner/manager edits cuisine tags, price level and kitchen prep time. (The pin is NOT editable here; see above.)
create function public.update_restaurant_listing(p_restaurant bigint, p_cuisines text[], p_price_level smallint, p_prep_minutes integer)
returns void language plpgsql security definer set search_path = '' as $$
declare v_clean text[];
begin
  if (select auth.uid()) is null then raise exception 'Authentication required' using errcode = '28000'; end if;
  if p_restaurant is null or not (select private.is_member(p_restaurant)) then
    raise exception 'Restaurant not found' using errcode = 'P0002';
  end if;
  if not (select private.can_manage(p_restaurant)) then
    raise exception 'Only the restaurant''s owner or manager can change this' using errcode = '42501';
  end if;
  if p_price_level is null or p_price_level not between 1 and 4 then
    raise exception 'Price level must be 1 to 4' using errcode = '22023';
  end if;
  if p_prep_minutes is null or p_prep_minutes not between 5 and 180 then
    raise exception 'Preparation time must be 5 to 180 minutes' using errcode = '22023';
  end if;
  -- trim, lower-case, drop blanks and duplicates, so "Pizza", " pizza " and "PIZZA" are one tag
  select coalesce(array_agg(distinct c order by c), '{}') into v_clean
  from (select lower(btrim(x)) as c from unnest(coalesce(p_cuisines, '{}')) x) t where c <> '';
  if cardinality(v_clean) > 5 then raise exception 'At most 5 cuisines' using errcode = '22023'; end if;
  if exists (select 1 from unnest(v_clean) c where length(c) not between 2 and 30) then
    raise exception 'Each cuisine must be 2 to 30 characters' using errcode = '22023';
  end if;
  update public.restaurants set cuisines = v_clean, price_level = p_price_level, prep_minutes = p_prep_minutes where id = p_restaurant;
end $$;

-- Cuisine chips for the public filter: only cuisines of active restaurants that have a pin.
create function public.list_cuisines() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(c order by c), '[]'::jsonb)
  from (select distinct unnest(cuisines) as c from public.restaurants where status = 'active' and lat is not null) t
$$;

-- THE NEARBY SEARCH (public). Everything is computed here so the browser never needs other restaurants' coordinates.
--   p_sort: 'distance' | 'eta' | 'rating'. Open restaurants always come before closed ones.
create function public.list_nearby_restaurants(
  p_lat double precision, p_lng double precision, p_radius_km numeric default 5,
  p_cuisine text default null, p_max_price smallint default null, p_min_rating numeric default null,
  p_max_eta integer default null, p_sort text default 'distance'
) returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_cuisine text := lower(nullif(btrim(p_cuisine), ''));
begin
  if p_lat is null or p_lng is null or p_lat in ('NaN', 'Infinity', '-Infinity') or p_lng in ('NaN', 'Infinity', '-Infinity')
     or p_lat not between -90 and 90 or p_lng not between -180 and 180 then
    raise exception 'A valid location is required' using errcode = '22023';
  end if;
  if p_radius_km is null or p_radius_km < 0.5 or p_radius_km > 50 then
    raise exception 'Radius must be between 0.5 and 50 km' using errcode = '22023';
  end if;
  if p_sort is null or p_sort not in ('distance', 'eta', 'rating') then
    raise exception 'Sort must be distance, eta or rating' using errcode = '22023';
  end if;
  if v_cuisine is not null and length(v_cuisine) > 30 then raise exception 'Cuisine is too long' using errcode = '22023'; end if;
  if p_max_price is not null and p_max_price not between 1 and 4 then raise exception 'Price level must be 1 to 4' using errcode = '22023'; end if;
  if p_min_rating is not null and p_min_rating not between 0 and 5 then raise exception 'Rating must be 0 to 5' using errcode = '22023'; end if;
  if p_max_eta is not null and p_max_eta not between 5 and 240 then raise exception 'Delivery time must be 5 to 240 minutes' using errcode = '22023'; end if;

  return coalesce((
    select jsonb_agg(to_jsonb(z) - 'sort_open' order by z.sort_open desc,
             case p_sort when 'distance' then z.distance_km when 'eta' then z.eta_min::double precision else null end nulls last,
             case when p_sort = 'rating' then -coalesce(z.rating_avg, 0) else null end nulls last,
             z.distance_km, z.id)
    from (
      select y.*, y.is_open as sort_open
      from (
        select x.id, x.name, x.slug, x.description, x.logo_url, x.address, x.is_open, x.price_level, x.cuisines, x.prep_minutes,
               x.base_delivery_fee::text as base_delivery_fee,
               round(x.dist::numeric, 1)::double precision as distance_km,
               -- eta: prep + road-adjusted travel, rounded UP to a multiple of 5 (an honest estimate, not a promise)
               (ceil((x.prep_minutes + ceil(x.dist * 1.3 / 25 * 60)) / 5.0) * 5)::int as eta_min,
               (ceil((x.prep_minutes + ceil(x.dist * 1.3 / 25 * 60)) / 5.0) * 5)::int + 10 as eta_max,
               rv.avg as rating_avg, coalesce(rv.n, 0) as rating_count,
               coalesce(cat.names, '{}') as categories, coalesce(ph.urls, '{}') as photos
        from (
          select r.*, private.distance_km(p_lat, p_lng, r.lat, r.lng) as dist
          from public.restaurants r
          where r.status = 'active' and r.lat is not null
            and r.lat between p_lat - (p_radius_km / 111.0)::double precision and p_lat + (p_radius_km / 111.0)::double precision   -- cheap box first
        ) x
        left join lateral (
          select round(avg(fr.rating)::numeric, 1) as avg, count(*) as n
          from public.food_reviews fr join public.food_items f on f.id = fr.food_id
          where f.restaurant_id = x.id and fr.status = 'approved'
        ) rv on true
        left join lateral (
          select array_agg(t.category_name order by t.cnt desc, t.category_name) as names
          from (select c.category_name, count(*) as cnt
                from public.categories c join public.food_items f on f.category_id = c.id and f.is_available
                where c.restaurant_id = x.id and c.status = 'active'
                group by c.id, c.category_name order by count(*) desc, c.category_name limit 4) t
        ) cat on true
        left join lateral (
          select array_agg(t.image_url) as urls
          from (select f.image_url from public.food_items f
                where f.restaurant_id = x.id and f.is_available and f.image_url is not null
                order by f.id limit 3) t
        ) ph on true
        where x.dist <= p_radius_km
          and (v_cuisine is null or v_cuisine = any (x.cuisines))
          and (p_max_price is null or x.price_level <= p_max_price)
          and (p_min_rating is null or coalesce(rv.avg, 0) >= p_min_rating)
      ) y
      where p_max_eta is null or y.eta_min <= p_max_eta
      limit 60
    ) z
  ), '[]'::jsonb);
end $$;

revoke execute on function public.get_restaurant_listing(bigint), public.update_restaurant_listing(bigint, text[], smallint, integer)
  from public, anon;
grant  execute on function public.get_restaurant_listing(bigint), public.update_restaurant_listing(bigint, text[], smallint, integer)
  to authenticated, service_role;
-- The two public reads: anyone may browse, signed in or not.
revoke execute on function public.list_cuisines(), public.list_nearby_restaurants(double precision, double precision, numeric, text, smallint, numeric, integer, text) from public;
grant  execute on function public.list_cuisines(), public.list_nearby_restaurants(double precision, double precision, numeric, text, smallint, numeric, integer, text)
  to anon, authenticated, service_role;
