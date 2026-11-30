import { useCallback, useEffect, useState } from 'react';
import { getOrderStage } from '../services/dispatchService';

const TEXT = {
  finding_rider: ['Finding a rider for your order', 'We are asking riders near the restaurant to pick it up.'],
  rider_assigned: ['A rider has accepted your order', 'They are on their way to collect it from the restaurant.'],
  on_the_way: ['Your order is on the way', 'The rider has collected it.'],
  delivered: ['Delivered', 'Enjoy your meal!'],
  failed: ['We could not deliver this order', 'The restaurant will contact you.'],
};

// What the customer sees about the rider: a stage only. Who the rider is, their phone and their position (apart from the map
// once the order is on the way) are never sent to customers.
export default function DeliveryStage({ orderId, orderStatus }) {
  const [stage, setStage] = useState(null);
  const load = useCallback(async () => {
    try { setStage(await getOrderStage(orderId)); } catch (e) { console.error(e); }
  }, [orderId]);
  useEffect(() => {
    load();
    const t = setInterval(load, 15000);          // customers cannot subscribe to deliveries, so this checks every 15 s
    return () => clearInterval(t);
  }, [load, orderStatus]);
  if (!stage || !TEXT[stage] || stage === 'delivered') return null;
  const [title, text] = TEXT[stage];
  return (
    <p className="delivery-stage" role="status" aria-live="polite">
      <strong>{title}.</strong> <span className="muted">{text}</span>
    </p>
  );
}
