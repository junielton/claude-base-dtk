import { formatMoney } from '../lib/money.mjs';

export function receiptEmail(order) {
  return `Thank you for order ${order.id}. You paid ${formatMoney(order.totalCents)}.`;
}
