import assert from 'node:assert/strict';
import { test } from 'node:test';
import { getOrdersExport } from '../src/routes/orders-export.mjs';

const customers = [{ id: 1, name: 'Ana' }, { id: 2, name: 'Silva, "Bo"' }];
const orders = [
  { id: 10, customerId: 1, totalCents: 1500 },
  { id: 11, customerId: 2, totalCents: 900 },
];

const db = {
  async query(sql, [first]) {
    if (sql.includes('FROM orders')) return orders;
    return customers.filter(({ id }) => [first].flat().includes(id));
  },
};

test('exports the orders of a period', async () => {
  const res = await getOrdersExport({ query: { from: '2026-01-01', to: '2026-01-31' } }, db);
  assert.equal(res.headers['content-type'], 'text/csv');
  assert.equal(res.body, 'order,customer,total_cents\n10,Ana,1500\n11,"Silva, ""Bo""",900\n');
});

test('refuses a bad period', async () => {
  const periods = [
    {},
    { from: 'x', to: '2026-01-31' },
    { from: '2026-02-01', to: '2026-02-31' },
    { from: '2026-02-01', to: '2026-01-01' },
  ];
  for (const query of periods) {
    await assert.rejects(getOrdersExport({ query }, db), { status: 400 });
  }
});
