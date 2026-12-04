import { customerById } from '../customers/repository.mjs';
import { csvCell } from '../lib/csv.mjs';
import { ordersBetween } from './repository.mjs';

export async function exportOrders(db, from, to) {
  const orders = await ordersBetween(db, from, to);
  const lines = ['order,customer,total_cents'];

  for (const order of orders) {
    const customer = await customerById(db, order.customerId);
    lines.push([order.id, csvCell(customer.name), order.totalCents].join(','));
  }

  return `${lines.join('\n')}\n`;
}
