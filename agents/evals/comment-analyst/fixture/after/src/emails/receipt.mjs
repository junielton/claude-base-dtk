import { formatMoney } from '../lib/money.mjs';

export function receiptEmail(order) {
  const paid = formatMoney(order.totalCents, { currency: order.currency });
  return `Thank you for order ${order.id}. You paid ${paid}.`;
}
