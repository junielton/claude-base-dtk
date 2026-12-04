export async function customerById(db, id) {
  const rows = await db.query('SELECT id, name, email FROM customers WHERE id = $1', [id]);
  return rows[0];
}

export async function customersByIds(db, ids) {
  return db.query('SELECT id, name, email FROM customers WHERE id = ANY($1)', [ids]);
}
