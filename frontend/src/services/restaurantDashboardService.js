import { supabase } from './supabase';

// Any member of the restaurant's team. Money fields come back null for kitchen staff: the database decides, not the screen.
export async function getRestaurantDashboard(restaurantId, from, to) {
  const { data, error } = await supabase.rpc('restaurant_dashboard', { p_restaurant: restaurantId, p_from: from, p_to: to });
  if (error) throw error;
  return data;
}
