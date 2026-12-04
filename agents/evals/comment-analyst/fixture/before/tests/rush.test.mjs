import assert from 'node:assert/strict';
import { test } from 'node:test';
import { rushTotal } from '../src/orders/rush.mjs';

test('a rush order costs 15% more', () => {
  assert.equal(rushTotal(10000), 11500);
});
