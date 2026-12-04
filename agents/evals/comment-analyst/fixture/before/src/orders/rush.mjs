import { applyDiscount } from './discount.mjs';

const RUSH_FEE_PERCENT = 15;

// A rush order costs more: a negative discount raises the total.
export function rushTotal(totalCents) {
  return applyDiscount(totalCents, -RUSH_FEE_PERCENT);
}
