import { supabase } from './supabase';
import { callFunction } from './edge';

// ---------- address search (Google Places, through our server: the Google key never reaches the browser) ----------
export function newSessionToken() {
  // One token per "typing, then picking" so Google bills the whole search as one session.
  return (globalThis.crypto?.randomUUID?.() ?? `${Date.now()}${Math.random().toString(36).slice(2)}`).replace(/[^A-Za-z0-9_-]/g, '');
}

export async function searchAddress(input, session, bias) {
  const data = await callFunction('geo/autocomplete', { input, session, bias });
  return data?.suggestions ?? [];
}

// { label, lat, lng } for a suggestion the customer picked (used only in their own browser to search nearby).
export async function getPlace(placeId, session) {
  return callFunction('geo/place', { place_id: placeId, session });
}

// The SERVER geocodes the picked place and saves the pin. Only an owner/manager (or admin) is allowed.
export async function saveRestaurantPin(restaurantId, placeId, session) {
  return callFunction('geo/save-restaurant-pin', { restaurant_id: restaurantId, place_id: placeId, session });
}

// ---------- nearby restaurants (public) ----------
export async function listNearbyRestaurants({ lat, lng, radiusKm = 5, cuisine = null, maxPrice = null, minRating = null, maxEta = null, sort = 'distance' }) {
  const { data, error } = await supabase.rpc('list_nearby_restaurants', {
    p_lat: lat, p_lng: lng, p_radius_km: radiusKm, p_cuisine: cuisine || null,
    p_max_price: maxPrice || null, p_min_rating: minRating || null, p_max_eta: maxEta || null, p_sort: sort,
  });
  if (error) throw error;
  return (data ?? []).map((r) => ({ ...r, rating_avg: r.rating_avg == null ? null : Number(r.rating_avg), rating_count: Number(r.rating_count) }));
}

export async function listCuisines() {
  const { data, error } = await supabase.rpc('list_cuisines');
  if (error) throw error;
  return data ?? [];
}

// ---------- a restaurant's own listing (owner/manager) ----------
export async function getRestaurantListing(restaurantId) {
  const { data, error } = await supabase.rpc('get_restaurant_listing', { p_restaurant: restaurantId });
  if (error) throw error;
  return data;
}

export async function updateRestaurantListing(restaurantId, { cuisines, priceLevel, prepMinutes }) {
  const { error } = await supabase.rpc('update_restaurant_listing', {
    p_restaurant: restaurantId, p_cuisines: cuisines, p_price_level: priceLevel, p_prep_minutes: prepMinutes,
  });
  if (error) throw error;
}
