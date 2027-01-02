import { supabase } from './supabase';

// Platform admin only; the database checks who is asking. Dates are Lagos calendar days (YYYY-MM-DD).
export async function getAdminDashboard(from, to) {
  const { data, error } = await supabase.rpc('admin_dashboard', { p_from: from, p_to: to });
  if (error) throw error;
  return data;
}
