export function applyDiscount(totalCents, percent) {
  return Math.round(totalCents * (1 - percent / 100));
}
