// customer_id is NOT NULL with a foreign key, so every order has a customer.
export async function ordersBetween(db, from, to) {
  return db.query(
    'SELECT id, customer_id AS "customerId", total_cents AS "totalCents" FROM orders'
      + ' WHERE created_on BETWEEN $1 AND $2 ORDER BY id',
    [from, to],
  );
}
