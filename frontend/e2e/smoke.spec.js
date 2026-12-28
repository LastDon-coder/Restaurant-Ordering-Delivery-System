import { expect, test } from '@playwright/test';

// No login needed. Safe checks of the public site.

test('the home page loads the public dish menu (no restaurant names)', async ({ page }) => {
  await page.goto('/');
  await expect(page.getByRole('heading', { level: 1 })).toContainText('Great food');
  await expect(page.locator('article.dish-card').first()).toBeVisible();
  await expect(page.getByText(/from every kitchen near you/i)).toBeVisible();
});

test('the home page has its own title, canonical link and description; private pages are noindex', async ({ page }) => {
  await page.goto('/');
  await expect(page).toHaveTitle(/^Vmart/);
  await expect(page.locator('link[rel="canonical"]')).toHaveAttribute('href', /\/$/);
  await expect(page.locator('meta[name="description"]')).toHaveAttribute('content', /.+/);
  await expect(page.locator('meta[name="robots"]')).toHaveCount(0);          // public page: indexable
  await page.goto('/cart');                                                   // redirects to /login, which is noindex
  await expect(page.locator('meta[name="robots"]')).toHaveAttribute('content', /noindex/);
});

test('searching dishes with no match shows an empty state', async ({ page }) => {
  await page.goto('/');
  await page.getByPlaceholder(/Search dishes/).fill('zzzz-no-such-dish');
  await expect(page.getByText('No dishes match your search')).toBeVisible();
});

test('old restaurant and nearby links go to the home page', async ({ page }) => {
  await page.goto('/r/does-not-exist');
  await expect(page).toHaveURL(/\/$/);
  await page.goto('/nearby');
  await expect(page).toHaveURL(/\/$/);
});

test('logged-out visitors are sent to the login page', async ({ page }) => {
  await page.goto('/cart');
  await expect(page).toHaveURL(/\/login/);
  await expect(page.getByRole('heading', { name: 'Log in' })).toBeVisible();
});

test('a wrong password shows a friendly message', async ({ page }) => {
  await page.goto('/login');
  await page.getByLabel('Email').fill('nobody-e2e@example.com');
  await page.getByLabel('Password').fill('definitely-wrong-password');
  await page.getByRole('button', { name: 'Log in' }).click();
  await expect(page.getByRole('alert')).toContainText('Incorrect email or password');
});

test('forgot-password rejects an invalid email without sending anything', async ({ page }) => {
  await page.goto('/login');
  await page.getByRole('link', { name: 'Forgot your password?' }).click();
  await expect(page).toHaveURL(/\/forgot-password/);
  await page.getByLabel('Email').fill('not-an-email');
  await page.getByRole('button', { name: 'Send reset link' }).click();
  await expect(page.getByRole('alert')).toContainText('valid email');
});

test('an expired reset link says so and offers a new one', async ({ page }) => {
  await page.goto('/reset-password');
  await expect(page.getByRole('heading', { name: 'Reset link expired' })).toBeVisible();
  await expect(page.getByRole('link', { name: 'Request a new reset link' })).toBeVisible();
});
