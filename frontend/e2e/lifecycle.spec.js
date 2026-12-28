import { expect, test } from '@playwright/test';
import { amounts, openAs, orderCard } from './helpers.js';

// One whole journey on the LIVE project, with the four e2e accounts:
//   admin adds a delivery area -> customer orders (cash on delivery) into it -> staff confirm, prepare, mark ready,
//   ask the nearest rider (dispatch) who accepts -> rider picks up and delivers -> customer rates the order and reviews the food ->
//   admin approves the review (visible on the menu) and then HIDES it again -> admin deletes the area.
// The test order itself stays in the database (marked "E2E TEST"). Everything public is undone at the end.

// Restaurant pages are gone, so a dish is found on the home page by searching its name.
// E2E_FOOD = the name of a dish that belongs to the e2e restaurant (and no other restaurant).
const FOOD = process.env.E2E_FOOD;
async function openDish(page) {
  if (!FOOD) throw new Error('Missing E2E_FOOD: the name of a dish at the e2e restaurant (see .env.e2e.example).');
  await page.goto('/');
  await page.getByPlaceholder(/Search dishes/).fill(FOOD);
  const card = page.locator('article.dish-card', { hasText: FOOD }).first();
  await expect(card).toBeVisible();
  return card;
}

test.describe.configure({ mode: 'serial' });

const stamp = Date.now();
const ZONE = `E2E Zone ${stamp}`;
const EXTRA = 123;
const MARKER = `E2E review ${stamp}`;
const s = { orderId: null, food: null, base: null, zoneCreated: false, approved: false };
const people = {};
// The e2e restaurant needs a map pin for dispatch (set it once with SQL, see supabase/tests/README.md). Override with env if needed.
const E2E_PIN = { lat: Number(process.env.E2E_PIN_LAT || 4.8156), lng: Number(process.env.E2E_PIN_LNG || 7.0498) };

test.beforeAll(async ({ browser }) => {
  test.setTimeout(300_000); // five logins in a row; a slow connection to the live project must not fail the whole file
  for (const role of ['admin', 'customer', 'staff', 'rider']) people[role] = await openAs(browser, role);
  people.visitor = await openAs(browser, null); // not logged in
});

test.afterAll(async () => {
  // Undo anything public, even if a step failed half way. Never throws.
  const admin = people.admin?.page;
  try {
    if (admin && s.approved) {
      await admin.goto('/staff/reviews');
      await admin.getByRole('tab', { name: 'Published' }).click();
      const card = admin.locator('li.order-card', { hasText: MARKER }).filter({ has: admin.getByRole('button', { name: 'Hide' }) });
      if (await card.count()) await card.first().getByRole('button', { name: 'Hide' }).click();
    }
    if (admin && s.zoneCreated) {
      await admin.goto('/admin/delivery');
      const zone = admin.locator('li.order-card', { hasText: ZONE });
      if (await zone.count()) {
        await zone.getByRole('button', { name: 'Delete' }).click();
        await admin.getByRole('button', { name: 'Yes, delete' }).click();
        await expect(zone).toHaveCount(0);
      }
    }
  } catch (e) {
    console.warn(`E2E cleanup problem (check Admin > Delivery and Reviews by hand): ${e.message}`);
  }
  if (s.orderId) console.log(`E2E test order #${s.orderId} (${s.food}) stays in the database, marked "E2E TEST".`);
  for (const p of Object.values(people)) await p.context.close();
});

test('admin adds a delivery area', async () => {
  const { page } = people.admin;
  await page.goto('/admin/delivery');
  await expect(page.getByRole('heading', { name: 'Delivery', exact: true })).toBeVisible();
  s.base = Number(await page.getByLabel('Standard fee (₦)').inputValue());
  await page.getByRole('button', { name: '+ Add area' }).click();
  await page.getByLabel('Area name').fill(ZONE);
  await page.getByLabel('Extra charge (₦)').fill(String(EXTRA));
  await page.getByRole('button', { name: 'Save', exact: true }).click();
  const card = page.locator('li.order-card', { hasText: ZONE });
  await expect(card).toBeVisible();
  s.zoneCreated = true;
  const pays = amounts(await card.innerText()).at(-1);
  expect(pays).toBe(s.base + EXTRA); // "Customer pays" = standard fee + extra
});

test('customer orders into that area (cash on delivery)', async () => {
  const { page } = people.customer;
  const card = await openDish(page);
  s.food = (await card.locator('h3').innerText()).trim();
  // Wait for the server's answer, not for the "Added ✓" label (it shows for only 1.5 seconds, so a slow page can miss it).
  const added = page.waitForResponse((r) => r.url().includes('/rpc/add_to_cart') && r.ok());
  await card.getByRole('button', { name: 'Add to cart' }).click();
  await added;

  await page.goto('/checkout/1');
  await page.getByLabel('Street address').fill('E2E TEST - do not prepare or deliver');
  await page.getByLabel('City').fill('Port Harcourt');
  await page.getByLabel('State').fill('Rivers');

  const fee = page.locator('.summary div', { hasText: 'Delivery fee' }).locator('dd');
  await expect.poll(async () => amounts(await fee.innerText())[0]).toBe(s.base); // standard fee for "Other area"

  const area = page.getByLabel('Area');
  const value = await area.locator('option', { hasText: ZONE }).getAttribute('value');
  await area.selectOption(value);
  await expect.poll(async () => amounts(await fee.innerText())[0]).toBe(s.base + EXTRA); // the server's price for the area

  await page.getByLabel('Cash on delivery').check();
  await page.getByRole('button', { name: 'Place order', exact: true }).click();
  await page.waitForURL(/\/orders\/\d+/);
  s.orderId = Number(/\/orders\/(\d+)/.exec(page.url())[1]);
  await expect(page.getByText(`Delivery fee (${ZONE})`)).toBeVisible();
});

test('staff confirm, prepare, mark ready and assign the rider', async () => {
  const { page } = people.staff;
  await page.goto('/staff/orders');
  const card = orderCard(page, s.orderId);
  await expect(card).toBeVisible();
  await expect(card).toContainText(ZONE); // the area is shown on the staff card
  // Each click re-renders the card with the new status, so wait for the status bar before the next step.
  const at = (label) => expect(card.getByRole('list', { name: `Order status: ${label}` })).toBeVisible();
  // Phase 6 (realtime): the customer is still on the order page and the rider is on an empty job list. Neither reloads.
  // 15 seconds is well under the slowest background refresh (20 s), so this only passes if the push update works.
  await people.rider.page.goto('/rider');
  await expect(people.rider.page.getByText('No deliveries assigned to you right now')).toBeVisible();
  await card.getByRole('button', { name: 'Confirm', exact: true }).click();
  await at('Confirmed');
  await expect(people.customer.page.getByRole('list', { name: 'Order status: Confirmed' })).toBeVisible({ timeout: 15_000 });
  await card.getByRole('button', { name: 'Start preparing' }).click();
  await at('Preparing');
  await card.getByRole('button', { name: 'Mark ready' }).click();
  await at('Ready for delivery');
  await expect(card).toContainText('Pending · no rider yet');

  // Dispatch: the rider goes online (faked position next to the restaurant pin), the restaurant finds riders, asks the
  // closest one, and the rider accepts. Without a Google key the ranking uses the straight-line estimate, which is fine here.
  const rider = people.rider;
  await rider.context.grantPermissions(['geolocation']);
  await rider.context.setGeolocation({ latitude: E2E_PIN.lat, longitude: E2E_PIN.lng });
  await rider.page.getByRole('button', { name: 'Go online' }).click();
  await expect(rider.page.getByRole('button', { name: 'Go offline' })).toBeVisible({ timeout: 20_000 });

  await page.goto('/restaurant/dispatch');
  const row = orderCard(page, s.orderId);
  await expect(row).toBeVisible();
  await row.getByRole('button', { name: 'Find riders' }).click();
  await expect(row.getByRole('button', { name: 'Ask E2E' })).toBeVisible({ timeout: 20_000 });
  await expect(row).not.toContainText(/\+?\d{9,}/); // no phone number anywhere on the restaurant's card
  await row.getByRole('button', { name: 'Ask E2E' }).click();
  await expect(row).toContainText('Waiting for');

  // Realtime: the request appears on the rider's already-open page without a reload; accepting creates the delivery.
  await expect(rider.page.getByText('New delivery request')).toBeVisible({ timeout: 20_000 });
  await rider.page.getByRole('button', { name: 'Accept', exact: true }).click();
  await expect(orderCard(rider.page, s.orderId)).toBeVisible({ timeout: 20_000 });
  await expect(row).toContainText('Accepted', { timeout: 20_000 });
});

test('rider picks up and delivers', async () => {
  const { page } = people.rider;
  await page.goto('/rider');
  const job = orderCard(page, s.orderId);
  await expect(job).toBeVisible();
  await expect(job).toContainText(ZONE); // the area is shown on the rider card
  await job.getByRole('button', { name: 'Picked up' }).click();

  // Phase 7 (live tracking): the rider shares a FAKED position (Port Harcourt) and the customer's already-open order page
  // must show the map with the rider's marker, without a reload. The OpenStreetMap tiles themselves are not asserted.
  await people.rider.context.grantPermissions(['geolocation']);
  await people.rider.context.setGeolocation({ latitude: 4.8156, longitude: 7.0498 });
  await job.getByRole('button', { name: 'Share live location with the customer' }).click();
  await expect(job.getByText(/Sharing your location/)).toBeVisible();
  await expect(job.getByText(/last sent/)).toBeVisible({ timeout: 20_000 });
  await expect(people.customer.page.locator('.tracking-map .rider-marker')).toBeVisible({ timeout: 25_000 });

  await job.getByRole('button', { name: /^Delivered/ }).click();
  await expect(job).toHaveCount(0); // delivered jobs leave the list
  await expect(people.customer.page.locator('.tracking')).toHaveCount(0, { timeout: 15_000 }); // the map goes away once delivered
});

test('customer rates the order and reviews the food', async () => {
  const { page } = people.customer;
  await page.goto(`/orders/${s.orderId}`);
  await expect(page.getByRole('heading', { name: 'Rate your order' })).toBeVisible();

  await page.getByRole('radiogroup', { name: 'Overall rating' }).getByRole('radio', { name: '4 stars' }).click();
  await page.getByRole('radiogroup', { name: 'Delivery rating' }).getByRole('radio', { name: '5 stars' }).click();
  await page.getByLabel('Comment (optional)').first().fill(MARKER);
  await page.getByRole('button', { name: 'Send rating' }).click();
  await expect(page.getByText('Thank you for your feedback')).toBeVisible();

  const item = page.locator('li.order-card', { hasText: s.food });
  await item.getByRole('button', { name: 'Review this item' }).click();
  await item.getByRole('radiogroup').getByRole('radio', { name: '5 stars' }).click();
  await item.getByLabel('Comment (optional)').fill(MARKER);
  await item.getByRole('button', { name: 'Post review' }).click();
  await expect(item.getByText('Waiting for approval')).toBeVisible();
});

test('an unapproved review is not public; the order rating stays private', async () => {
  const { page } = people.visitor;
  const card = await openDish(page);
  const reviews = card.getByRole('button', { name: /^Reviews$/ });
  if (await reviews.count()) {
    await reviews.click();
    await expect(card.getByText('Loading reviews…')).toHaveCount(0);
  }
  await expect(card).not.toContainText(MARKER);
});

test('admin approves the review and it appears on the menu; staff see the order rating', async () => {
  const admin = people.admin.page;
  await admin.goto('/staff/reviews');
  const pending = admin.locator('li.order-card', { hasText: MARKER }).filter({ has: admin.getByRole('button', { name: 'Approve' }) });
  await expect(pending).toHaveCount(1);
  await expect(pending).toContainText(s.food);
  await pending.getByRole('button', { name: 'Approve' }).click();
  await expect(pending).toHaveCount(0);
  s.approved = true;
  await expect(admin.getByText(MARKER).first()).toBeVisible(); // the private order rating shows lower on the page

  const visitor = people.visitor.page;
  const card = await openDish(visitor);
  await card.getByRole('button', { name: /^Reviews$/ }).click();
  await expect(card.getByText(MARKER)).toBeVisible();

  const staff = people.staff.page;
  await staff.goto('/staff/reviews');
  await expect(staff.getByText(MARKER)).toBeVisible();
  await expect(staff.getByRole('button', { name: 'Approve' })).toHaveCount(0);
});

test('admin hides the review again so it is not left on the live menu', async () => {
  const admin = people.admin.page;
  await admin.goto('/staff/reviews');
  await admin.getByRole('tab', { name: 'Published' }).click();
  const card = admin.locator('li.order-card', { hasText: MARKER }).filter({ has: admin.getByRole('button', { name: 'Hide' }) });
  await expect(card).toHaveCount(1);
  await card.getByRole('button', { name: 'Hide' }).click();
  await expect(card).toHaveCount(0);
  s.approved = false;

  const visitor = people.visitor.page;
  const menuCard = await openDish(visitor);
  const reviews = menuCard.getByRole('button', { name: /^Reviews$/ });
  if (await reviews.count()) {
    await reviews.click();
    await expect(menuCard.getByText('Loading reviews…')).toHaveCount(0);
  }
  await expect(menuCard).not.toContainText(MARKER);
});
