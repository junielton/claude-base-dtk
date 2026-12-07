import { HttpError } from '../lib/http-error.mjs';
import { formatMoney } from '../lib/money.mjs';
import { applyDiscount } from '../orders/discount.mjs';
import { rushTotal } from '../orders/rush.mjs';

// POST /checkout
export async function checkout(req) {
  const { items, rush, discountPercent = 0, currency } = req.body;
  if (!Array.isArray(items) || items.length === 0) throw new HttpError(400, 'items is required');

  let totalCents = items.reduce((sum, item) => sum + item.priceCents * item.quantity, 0);
  totalCents = applyDiscount(totalCents, discountPercent);
  if (rush) totalCents = rushTotal(totalCents);

  return { status: 200, body: { totalCents, total: formatMoney(totalCents, { currency }) } };
}
