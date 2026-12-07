# Move `land-prs` into dtk, with native `gh stack` support

Status: approved · 2026-12-07

## Intent

`land-prs` lives today as a personal skill in `~/.claude/skills/land-prs`. It becomes
`skills/land-prs` in the dtk plugin (`/dtk:land-prs`), so it is versioned, tested by
CI and usable by anyone who installs dtk. While moving it, teach it GitHub's native
stacked pull requests (`gh stack`), which landed a 3-PR stack (#34 → #35 → #36) in one
atomic merge on 2026-12-07.

## Goals

- `skills/land-prs/SKILL.md` + `LESSONS.md` in dtk, same behaviour as today.
- Stacked PRs land through `gh stack link` + `gh stack merge` when the `gh-stack`
  extension is installed.
- Without the extension: the skill still works (manual path) and tells the user,
  once per run, that installing it makes stacks safer and faster.

## Non-goals

- No change to triage buckets A/B/C/D, the fix loop or the merge gates.
- No merge queue support (needs an org repo + ruleset + `merge_group` trigger).
- No change to `git-rebase-onto` (it has uncommitted work in the main checkout).

## Anti-goals

- Anything personal shipped in dtk (names, logins, private skills, session-manager-only
  verbs as a hard requirement). dtk is English and white-label.
- Making `gh-stack` a hard requirement.

## Approach (picked: preferred with fallback)

| Option | Trade-off |
|---|---|
| **Preferred + fallback (picked)** | Uses `gh stack` when present; manual safe path otherwise. Two paths to document. |
| Required for stacks | Simpler, but blocks users who cannot install extensions. |

## Design

**1. White-label pass** — the same substitutions `address-review` already uses:

| Today | In dtk |
|---|---|
| a hardcoded author login | the authenticated user (`gh api user --jq .login`) |
| a personal voice skill | `scripts/review/voice-resolver.sh` (fallback: neutral wording) |
| tool-specific orchestration verbs and a fixed monitoring loop | generic: one agent per item with an isolated worktree; Harnu verbs only as "if available" |
| a single hardcoded TTS command | the notify chain `address-review` uses: `say`, then a Linux speech command, then `notify-send`, then a printed line |
| Laravel `docker inspect laravel.test` check | generic rule: assert the test environment mounts THIS worktree; the Laravel command as an example |
| first-person references to the skill's original owner | neutral wording |
| `address-review`, `learn-from-review`, `git-rebase-onto`, `report-back` | `dtk:` prefixed names |

`LESSONS.md` moves too, with PR numbers and branch names replaced by neutral
placeholders; the incident and the rule stay.

**2. Stack detection (triage).** An item whose `baseRefName` is the head of another
listed PR is part of a stack. Triage reports each stack as one row group, bottom to top.

**3. `gh stack` path (extension present: `gh extension list | grep gh-stack`).**
- Link: `gh stack link <bottom> … <top>` (PR URLs, bottom to top). Record the stack
  number it prints.
- Merge (step 5, only when asked, only bucket B for EVERY PR in the stack):
  same gates as today (checks green on current head, `mergeStateStatus` CLEAN, read in
  a separate call), then `gh stack merge <stack-number> --<method> --yes`.
  Pass the stack number, never a bare PR number: a bare number is resolved as a stack
  number first.
- Verify: every PR `MERGED`, every head SHA an ancestor of `origin/<base>`.
- Then delete the remote branches (no child PR depends on them anymore).

**4. Manual path (no extension).** Today's sequence, made explicit for stacks: merge
bottom first with `--match-head-commit`, retarget the child to the stack base
(`gh pr edit <child> --base main`) BEFORE deleting the merged branch, re-triage, repeat.

**5. Install notice.** When triage finds at least one stack and the extension is
missing, print once, before the bucket table:
`Tip: this batch has stacked PRs. Install GitHub's stack extension for atomic stack
merges: gh extension install github/gh-stack`. Never install it on the user's behalf.

## Delivery

- One branch / one PR in dtk: `skills/land-prs/{SKILL.md,LESSONS.md}`, README skills
  table row, CHANGELOG if the repo uses one.
- `claude plugin validate --strict .` passes; existing CI suites stay green.
- After the PR merges: delete `~/.claude/skills/land-prs` so `land-prs` and
  `dtk:land-prs` do not both trigger (my call; say if you want to keep it).

## Left to the builder

Exact wording of the SKILL.md sections, where the stack rules sit in the file, and
the README row text.
