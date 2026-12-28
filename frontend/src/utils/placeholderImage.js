// Stock photos (Unsplash) used ONLY when a dish has no photo of its own.
// Remove this file and the images.unsplash.com entry in vercel.json once restaurants upload real photos.
const u = (id, w) => `https://images.unsplash.com/photo-${id}?auto=format&fit=crop&w=${w}&q=70`;

const BY_KEYWORD = [
  [/burger|fries/i, '1568901346375-23c9450c58cd'],
  [/pizza/i, '1565299624946-b28f40a0ae38'],
  [/suya|grill|bbq|barbecue|skewer|chicken/i, '1555939594-58d7cb561ad1'],
  [/soup|stew|pepper/i, '1547592166-23ac45744acd'],
  [/rice|jollof|ofada|bowl/i, '1512621776951-a57141f2eefd'],
  [/salad|veg/i, '1540189549336-e6e99c3679fe'],
  [/drink|juice|smoothie|cocktail/i, '1544145945-f90425340c7e'],
  [/snack|bread|pastry|cake/i, '1509440159596-0249088772ff'],
];
const GENERAL = ['1504674900247-0877df9cc836', '1493770348161-369560ae357d', '1476224203421-9ac39bcb3327', '1414235077428-338989a2e8c0'];

export function placeholderFoodImage(food, width = 600) {
  const text = `${food.category ?? ''} ${food.food_name ?? ''}`;
  const hit = BY_KEYWORD.find(([re]) => re.test(text));
  if (hit) return u(hit[1], width);
  return u(GENERAL[Number(food.id) % GENERAL.length || 0], width);
}

export const HERO_IMAGE = u('1504674900247-0877df9cc836', 1600);
