// The five delivery stages a restaurant sees, in plain words. (failed is the sixth, for a delivery that could not be made.)
export const DISPATCH_LABEL = {
  pending: 'Pending · no rider yet',
  assigned: 'Assigned · waiting for the rider to accept',
  accepted: 'Accepted · rider heading to the restaurant',
  picked_up: 'Picked up · on the way',
  delivered: 'Delivered',
  failed: 'Delivery failed',
};
const CLASS = { pending: 'pill-wait', assigned: 'pill-wait', accepted: 'pill-ok', picked_up: 'pill-ok', delivered: 'pill-ok', failed: 'pill-failed' };

export default function DispatchChip({ state }) {
  return <span className={`pill dispatch-chip ${CLASS[state] ?? ''}`}>{DISPATCH_LABEL[state] ?? state}</span>;
}

export const RIDER_STATUS_LABEL = { available: 'Available', busy: 'Busy', on_delivery: 'On delivery', offline: 'Offline' };
export function RiderStatusChip({ status }) {
  return <span className={`pill rider-status rider-${status}`}>{RIDER_STATUS_LABEL[status] ?? status}</span>;
}
