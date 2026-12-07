import { HttpError } from '../lib/http-error.mjs';
import { exportOrders } from '../orders/export.mjs';

// A real calendar day: 2026-02-31 parses, but it does not come back as the same day.
function isDay(value) {
  const date = /^\d{4}-\d{2}-\d{2}$/.test(value) ? new Date(value) : new Date(NaN);
  return !Number.isNaN(date.getTime()) && date.toISOString().startsWith(value);
}

function day(value, name) {
  if (!isDay(value)) throw new HttpError(400, `${name} must be a date like 2026-01-31`);
  return value;
}

// GET /orders/export?from=2026-01-01&to=2026-01-31
export async function getOrdersExport(req, db) {
  const from = day(req.query.from, 'from');
  const to = day(req.query.to, 'to');
  if (from > to) throw new HttpError(400, 'from must not be after to');

  const body = await exportOrders(db, from, to);
  return { status: 200, headers: { 'content-type': 'text/csv' }, body };
}
