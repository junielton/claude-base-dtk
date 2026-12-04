# Conventions

- Money is an integer number of cents everywhere. Format it only when it is shown, with
  `formatMoney`.
- `db.query(sql, params)` is one round trip to Postgres. Repository functions are the only
  place that calls it.
- Route handlers check the request before they call anything else. They throw `HttpError`
  for a bad request. The functions they call take values that were already checked.
- Every change comes with a test in `tests/`, run with `npm test`.
