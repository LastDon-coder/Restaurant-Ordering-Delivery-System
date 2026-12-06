import { supabase } from './supabase';

// Admin only (the database refuses anyone else). Read-only list of online payments that need a human look.
export async function adminPaymentReconciliation(days = 30) {
  const { data, error } = await supabase.rpc('admin_payment_reconciliation', { p_days: days });
  if (error) throw error;
  return data ?? [];
}
