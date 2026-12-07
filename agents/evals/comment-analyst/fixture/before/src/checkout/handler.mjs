import { HttpError } from '../lib/http-error.mjs';
import { formatMoney } from '../lib/money.mjs';
import { rushTotal } from '../orders/rush.mjs';

// POST /checkout
export async function checkout(req) {
  const { items, rush } = req.body;
  if (!Array.isArray(items) || items.length === 0) throw new HttpError(400, 'items is required');

  let totalCents = 0;
  for (let i = 0; i < items.length; i += 1) {
    totalCents = totalCents + items[i].priceCents * items[i].quantity;
  }
  if (rush) totalCents = rushTotal(totalCents);

  return { status: 200, body: { totalCents, total: formatMoney(totalCents) } };
}
