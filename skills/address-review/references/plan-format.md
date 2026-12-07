# The plan file

`memories/reviews/PR-<n>/address-<N>.md` is what the user approves and what the replies are posted from. Write it in the user's language, except the replies, the headings' ids and verdicts, and the markers.

````markdown
# Address review: PR #7 · acme/shop

Head `<head_sha>` on `<head_ref>`
Totals: 2 fixes in 2 commits · 3 replies · 1 decision · new review from: nobody (bo has an open decision)

## Changes, in order

1. `fix(export): load the customers in one query` · thread-101 · `src/orders/export.mjs`, `tests/orders-export.test.mjs`
2. `fix(checkout): refuse a discount outside 0-100` · thread-102 · `src/checkout/handler.mjs`, `tests/checkout.test.mjs`

## Comments

### 1. thread-101 · valid · bo · `src/orders/export.mjs:10`

> CR: this runs one query per order.

- Reason: <why, citing file:line>
- Change 1: <what changes>
- Test: <how it is proved>

<!-- reply:thread-101 -->
The export now loads all the customers in one query.
<!-- /reply -->

### 2. thread-103 · not-applicable · bo · `src/orders/export.mjs:5`

> CR: `from` and `to` are never validated.

- Reason: <the line that disproves it>
- Change: none. The thread stays open

<!-- reply:thread-103 -->
Both are checked in `src/routes/orders-export.mjs` before this runs.
<!-- /reply -->

### 3. review-201 · needs-decision · bo · review summary

> Should this export be CSV or XLSX?

- Reason: <why the code cannot settle it>
- Option 1, Keep CSV: <change, files, test, or no change>

<!-- reply:review-201:1 -->
<the exact reply for this option>
<!-- /reply -->

- Option 2, Switch to XLSX: <change, files, test>

<!-- reply:review-201:2 -->
<the exact reply for this option>
<!-- /reply -->

## Critic

- O1 breaks · thread-102: <the problem> → plan revised: <how>
- O2 weak · thread-101: <the problem> → kept: <the line that answers it>

## Lessons

- Performance · High · <title>: <rule>
````

- **Every entry of `items` has a heading**, in the form `### <number>. <item id> · <verdict> · <author> · <where>`. The verdict is one of the analyst's six, or `blocked` when the analyst failed twice.
- **Markers stand alone on their line.** `<!-- reply:<item id> -->` opens the exact text to post and `<!-- /reply -->` closes it. A decision has one block per option, `<!-- reply:<item id>:<option number> -->`, in the order the screen shows them. A `no-action` or `blocked` item has no block.
- **Quote enough of the comment** for the user to judge the verdict without opening the PR.
- **Notes go under the heading**, as a bullet: `No write access to the repository`, `May be answered already: you commented after it`, `The analyst said <verdict>; changed because <file:line>`, `Same change as thread-101`.
- `## Critic` says `Not needed` when step 4 did not run, and `No objections` when it found none. `## Lessons` says `None` without candidates.
- In `auto`, the items the table does not allow keep their full analysis, with the note `Not run in auto: <why>`, and the totals leave them out.
