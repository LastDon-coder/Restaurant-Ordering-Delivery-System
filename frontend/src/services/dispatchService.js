import { supabase } from './supabase';
import { callFunction } from './edge';

async function rpc(name, args) {
  const { data, error } = await supabase.rpc(name, args);
  if (error) throw error;
  return data;
}

// ---------- restaurant side ----------
// Ranks the online riders by real driving time (Google Routes, server side) and stores the queue. No contact details come back.
export async function rankRiders(orderId) {
  return callFunction('geo/rank-riders', { order_id: orderId });   // { riders: [...], google: boolean }
}
export const listNearbyRiders = (restaurantId, radiusKm = 10) => rpc('list_nearby_riders', { p_restaurant: restaurantId, p_radius_km: radiusKm });
export const getDispatchBoard = (restaurantId) => rpc('get_dispatch_board', { p_restaurant: restaurantId });
export const dispatchOffer = (orderId, riderId) => rpc('dispatch_offer', { p_order: orderId, p_rider: riderId });
export const dispatchCancel = (orderId) => rpc('dispatch_cancel', { p_order: orderId });

// ---------- rider side ----------
export const riderGetPresence = () => rpc('rider_get_presence');
export const riderSetStatus = (status, pos) =>
  rpc('rider_set_status', { p_status: status, p_lat: pos?.lat ?? null, p_lng: pos?.lng ?? null, p_accuracy: pos?.accuracy ?? null });
export const riderUpdatePresence = (pos) => rpc('rider_update_presence', { p_lat: pos.lat, p_lng: pos.lng, p_accuracy: pos.accuracy ?? null });
export const getMyOffers = () => rpc('get_my_offers');
export const riderRespondOffer = (offerId, accept) => rpc('rider_respond_offer', { p_offer: offerId, p_accept: accept });

// ---------- customer side: a stage, never an identity ----------
export async function getOrderStage(orderId) {
  const data = await rpc('get_order_stage', { p_order: orderId });
  return data?.stage ?? null;
}
