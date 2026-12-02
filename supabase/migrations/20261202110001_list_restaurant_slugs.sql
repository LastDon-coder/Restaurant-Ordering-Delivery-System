-- The sitemap needs EVERY active restaurant, but list_restaurants stops at 100 (it is built for the home page).
-- This returns only the public slug + last-change time, nothing else, so it is safe for anonymous callers.
create function public.list_restaurant_slugs() returns jsonb
language sql stable security definer set search_path = '' as $$
  select coalesce(jsonb_agg(jsonb_build_object('slug', r.slug) order by r.slug), '[]'::jsonb)
  from public.restaurants r where r.status = 'active'
$$;
revoke execute on function public.list_restaurant_slugs() from public;
grant execute on function public.list_restaurant_slugs() to anon, authenticated, service_role;
