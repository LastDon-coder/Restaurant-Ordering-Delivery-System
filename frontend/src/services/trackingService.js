import { supabase } from './supabase';

// The rider's latest point for an order, or null. Row Level Security decides who gets it back: the customer who placed
// the order, that restaurant's team, the admin and the rider themselves. Everyone else (and anyone once the delivery has
// ended, because the point is deleted then) gets null.
export async function getOrderLocation(orderId) {
  const { data, error } = await supabase
    .from('delivery_locations')
    .select('lat, lng, accuracy_m, updated_at')
    .eq('order_id', orderId)
    .maybeSingle();
  if (error) throw error;
  return data;
}
