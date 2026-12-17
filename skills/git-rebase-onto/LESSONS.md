# Lessons — git-rebase-onto

Corrections absorbed from real sessions. Read before running the skill; apply
every rule. Managed by skill-learn — groomed into SKILL.md when patterns repeat.

### default-target-is-origin-default-branch
**Date:** 2026-12-17 · **Target:** Step 1 (Identify the three refs)

**Rule:** Never wait for the user to type the target branch: resolve it yourself. The
default newbase is `origin/<default branch>`
(`gh repo view --json defaultBranchRef --jq .defaultBranchRef.name`). It changes only when
the PR's `baseRefName` is another branch (a stack, so the PR graph wins) or the user named
a different target. State which ref you resolved and go on.

**Observed drift:** the user invoked the skill with a symptom ("CI is red, main already has
the fix") and the skill still treated the target as something the user had to spell out.
The user's correction: the default should always be `origin/main`, so nobody has to type it.

### decisions-end-the-turn-with-ask-user-question
**Date:** 2026-12-17 · **Target:** Step 3 (Confirm the cut point with the user), and every
other point that needs a yes or a choice

**Rule:** When a step needs the user's yes or a choice (the cut-point confirmation, an
ambiguous cut point, a conflict with real options), end the turn with an `AskUserQuestion`
call: the summary goes in the message above it, the options are clickable (for the cut
point: run the rebase and force-push with lease / change the cut point / stop). Never end
the turn with the question as plain text.

**Observed drift:** the skill showed the cut point and the commits to replay, then closed
the message with a prose question. The user's correction: end the round with a real
question through the ask-user tool, so the answer is one click.
