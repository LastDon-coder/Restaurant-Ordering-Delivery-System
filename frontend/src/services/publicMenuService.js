import { supabase } from './supabase';

// Public food menu. These database functions never return a restaurant id, name, slug, phone or address,
// so nothing here can reveal which restaurant a dish comes from.

// [{ name, count }]: categories merged across restaurants.
export async function listPublicCategories() {
  const { data, error } = await supabase.rpc('list_public_categories');
  if (error) throw error;
  return data ?? [];
}

// { items: [{ id, food_name, description, price, image_url, category, orderable, distance_km }], has_more }
// sort: 'newest' | 'price_asc' | 'price_desc' | 'nearest' (nearest needs lat and lng).
export async function listPublicFoods({ search, category, lat, lng, sort = 'newest', limit = 12, offset = 0 } = {}) {
  const args = { p_sort: sort, p_limit: limit, p_offset: offset };
  if (search) args.p_search = search;
  if (category) args.p_category = category;
  if (lat != null && lng != null) {
    args.p_lat = lat;
    args.p_lng = lng;
  }
  const { data, error } = await supabase.rpc('list_public_foods', args);
  if (error) throw error;
  return { items: data?.items ?? [], has_more: Boolean(data?.has_more) };
}
