import assert from 'node:assert/strict';
import { test } from 'node:test';
import { totalsByCustomer } from '../src/orders/totals.mjs';

test('keeps the order of the first order, not of the customer id', () => {
  const totals = totalsByCustomer([
    { customerId: 42, totalCents: 100 },
    { customerId: 7, totalCents: 200 },
    { customerId: 42, totalCents: 50 },
  ]);
  assert.deepEqual([...totals], [[42, 150], [7, 200]]);
});
