import assert from 'node:assert/strict';
import { test } from 'node:test';
import { checkout } from '../src/checkout/handler.mjs';

const items = [{ priceCents: 2500, quantity: 2 }, { priceCents: 5000, quantity: 1 }];

test('adds up the items', async () => {
  const res = await checkout({ body: { items } });
  assert.deepEqual(res.body, { totalCents: 10000, total: '$100.00' });
});

test('refuses an empty cart', async () => {
  await assert.rejects(checkout({ body: { items: [] } }), { status: 400 });
});

test('takes the discount off the total', async () => {
  const res = await checkout({ body: { items, discountPercent: 10 } });
  assert.equal(res.body.totalCents, 9000);
});

test('shows the total in the currency of the cart', async () => {
  const res = await checkout({ body: { items, currency: 'EUR' } });
  assert.equal(res.body.total, '€100.00');
});
