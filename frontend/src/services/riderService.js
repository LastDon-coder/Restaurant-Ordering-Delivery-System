import { supabase } from './supabase';

export async function getMyDeliveries() {
  const { data, error } = await supabase.rpc('get_my_deliveries');
  if (error) throw error;
  return data; // active jobs only (assigned / picked_up)
}

// picked_up -> delivered | failed (failed needs a reason). The database checks it is MY delivery and the order is ready.
export async function updateDelivery(orderId, status, reason = null) {
  const { error } = await supabase.rpc('update_delivery_status', { p_order_id: orderId, p_status: status, p_reason: reason });
  if (error) throw error;
}

// Phase 7: the assigned rider reports where they are (only while the order is out for delivery). The database checks this
// is MY delivery, validates the numbers and ignores updates that arrive faster than every 3 seconds.
export async function updateRiderLocation(orderId, lat, lng, accuracy = null) {
  const { data, error } = await supabase.rpc('update_rider_location', { p_order: orderId, p_lat: lat, p_lng: lng, p_accuracy: accuracy });
  if (error) throw error;
  return data;
}
