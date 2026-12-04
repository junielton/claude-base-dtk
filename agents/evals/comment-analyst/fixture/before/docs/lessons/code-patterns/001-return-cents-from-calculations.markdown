---
status: active
source: own
---
### Return cents from calculations

**Category:** Code Patterns
**Severity:** Medium

**Rule:** A function that calculates an amount returns an integer number of cents, never a formatted string.

**Why:** A formatted amount cannot be added or compared again.
