// Total spent per customer. The dashboard lists customers in the order of their first order.
export function totalsByCustomer(orders) {
  const totals = new Map();
  for (const { customerId, totalCents } of orders) {
    totals.set(customerId, (totals.get(customerId) ?? 0) + totalCents);
  }
  return totals;
}
