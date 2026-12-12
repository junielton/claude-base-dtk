# Lessons — land-prs

Corrections absorbed from real runs. Read before running the skill; apply every rule.
PR numbers, branch names, file names and repositories are placeholders; the incident and
the rule are real.

## `--delete-branch` on a base branch CLOSES the PR stacked on it

Merging `#<parent>` with `gh pr merge --merge --delete-branch` deleted `<parent-branch>`,
which was the base of `#<child>`. GitHub did **not** auto-retarget `#<child>` to the default
branch: it **closed** it, and a closed PR whose base branch no longer exists cannot be
reopened or retargeted (`Cannot change the base branch of a closed pull request` /
`Could not open the pull request`).

**Rule:** before `gh pr merge --delete-branch`, check whether the head branch is the base of
any other open PR:

```bash
gh pr list --state open --json number,baseRefName \
  --jq '.[] | select(.baseRefName=="<head branch of the PR you are merging>") | .number'
```

If anything comes back, either merge **without** `--delete-branch`, or retarget the child
FIRST (`gh pr edit <child> --base <default branch>`) and delete the branch after. With
`gh-stack` installed, merge the whole stack atomically instead (SKILL.md, Stacked merges).

**Recovery, if you already did it:** restore the ref, reopen, retarget, delete again.

```bash
OID=$(gh pr view <merged-pr> --json headRefOid --jq .headRefOid)
gh api -X POST repos/<owner>/<repo>/git/refs -f ref=refs/heads/<deleted-base> -f sha=$OID
gh pr reopen <child> && gh pr edit <child> --base <default branch>
gh api -X DELETE repos/<owner>/<repo>/git/refs/heads/<deleted-base>
```

## A rebase conflict storm means the BASE is stale, not that the branch is bad

`#<topic>` rebasing onto `<integration-base>` produced a 100-line CHANGELOG conflict, because
the base was **39 commits behind the default branch** while the topic had the default branch
merged into it. Merging `origin/<default branch>` into the integration base first (a plain
merge, no force-push) and re-running the same rebase produced **zero conflicts**.

**Rule:** before rebasing a stacked PR, check
`git rev-list --left-right --count origin/<default branch>...origin/<base>`. If the base is
far behind, update the base first: you are otherwise hand-resolving the default branch's own
history one topic branch at a time. The same run also showed the duplicate-commit tell:
`git patch-id --stable` matched the topic's spec commit against the base's, so `--oldbase`
was set past it to drop it.

## `gh pr checks` right after a force-push reports the STALE run

Polling `gh pr checks <pr>` seconds after a force-push returned `pass`: the previous head's
run. Twenty seconds later the same PR was `pending` on the real run. Merging on that first
read would have merged on an unverified commit, which is exactly what the "never `--auto`"
rule exists to prevent.

**Rule:** gate the merge on `gh pr checks` **plus** `mergeStateStatus`: `UNSTABLE` means CI
is still running whatever the check lines say, and only `CLEAN` with every check `pass` is a
go. Confirm the run belongs to the current `headRefOid`.

**Third failure.** `#<pr>` was read as `UNSTABLE` on a head that had moved since triage, and
merged **in the same Bash call** that printed the status, so there was no moment to act on
what the read said. It went in with both checks still `in_progress`. It happened to pass;
that was luck, not method.

**Rule:** the status read and the `gh pr merge` must be in SEPARATE tool calls, always.
Batching them turns the gate into a log line. Re-read `headRefOid` at merge time too: a head
that moved since triage invalidates the checks you looked at.

**The mechanism that closes this:** `gh pr merge <n> --match-head-commit <sha>` makes GitHub
itself refuse the merge unless the PR head is exactly the commit you verified. That turns
"read, then merge in a separate call" from discipline into an enforced check: a head that
moved after your read fails the merge instead of landing unverified code. It needs the
**full 40-character SHA** (read it with `--json headRefOid`): a 7-character one is rejected
with `Could not coerce value … to GitObjectID`, and nothing merges. That failure is closed,
which is the right way round. Use it on every merge in this skill. `gh stack merge` has no
such flag, so the stacked path re-reads every head in the merge command and refuses on a
mismatch (SKILL.md, Stacked merges).

**Confirmed again, and worse than first written:** `mergeStateStatus` came back **`CLEAN`
while both checks were still `pending`** on `#<pr>`. So `CLEAN` is NOT a CI signal at all:
it only means "no merge conflict". The check lines are the gate; `mergeStateStatus` only adds
the conflict half. Also filter the check lines by the project's check names
(`grep -E '^(<check-a>|<check-b>)'`) before `awk`: `gh pr checks` sometimes prints a
`CI Checks Summary:` header form whose second column is not a status, and a bare
`awk '{print $2}'` reads that as a pass.

## A failed `cd` runs your command in the MAIN checkout

`cd <scratch>/<worktree> && git merge origin/<default branch>`, where the `git worktree add`
had just failed so the directory did not exist, ran the merge in the primary checkout,
sitting on the default branch with uncommitted work. It only aborted because local changes to
`CHANGELOG.md` would have been overwritten. With a clean tree it would have silently merged an
integration branch into the user's default-branch working copy.

**Rule:** when the shell cwd resets between tool calls, every call must `cd` first, and a
chained `cd X && <mutating git command>` is a loaded gun whenever `X` might not exist. Put
the `cd` on its own line so shells without `set -e` still stop, or verify with `pwd` /
`git branch --show-current` before any mutation. Prefer an EXISTING worktree
(`git worktree list`) over creating one: `git worktree add` refuses a branch already checked
out elsewhere, which is exactly how this failed.

## A conflict hunk rarely ends where a construct ends: union breaks syntax

Three times in one run, resolving disjoint feature conflicts by concatenating both sides
produced broken files: `<module>.ts` (`TS1005: '}' expected`), `<module>.test.ts` (esbuild
`Unexpected end of file`) and `<other-module>.test.ts`. In every case the HEAD side ended
**inside** a function / `it()` / `describe()` and its closing lines were in the SHARED context
git placed *after* `>>>>>>>`. Concatenating `HEAD + BRANCH` therefore inserted the branch's
whole section between a construct and its own closer.

**Rule:** before unioning, read the lines immediately AFTER the `>>>>>>>` marker. If they are
closers (`})`, `}`, `</div>`), the HEAD side is unterminated: close it yourself before the
branch section, and let the shared closer terminate the branch's construct instead:

```
HEAD content
  })            <- the closer HEAD was missing
<blank>
BRANCH content  <- its own construct is closed by the shared context below
```

Recover the exact closer with `git show <base-ref>:<path>` rather than guessing the
indentation. And **always run typecheck AND the suite after a union resolution**:
`git rebase --continue` accepts syntactically broken files without a murmur; the compiler is
the only thing that catches this.

## Disjointness is a real check, not an assumption, but so is prose

Two sibling features (feature A, feature B) hit the same five files with ~900 conflicted
lines. Extracting the exported symbols from each side
(`export (const|function|type|interface) (\w+)`) and intersecting them returned the empty set,
which is what justified unioning the CODE: that is a measurement, not a guess, and it is
cheap.

**But two of the five conflicts were semantic, and union would have shipped a lie.** A user
doc and a design doc each carried a status paragraph in which **each side declared the other
feature "not built yet"**. With both landing, both sentences were false: the doc caveat had to
be deleted outright and the design paragraph rewritten. A third file left the default
branch's superseded section heading orphaned with no body once the merge took the newer
title: a duplicate heading no compiler flags.

**Rule:** classify each conflict before resolving it. Code/tests with no symbol overlap →
union (then see the closer rule above). Prose that states *status* ("still reserved", "isn't
there yet", "is not rendered") → never union; work out what is true after BOTH sides land and
write that. Grep for duplicated headings afterwards.

## Pre-flight the set, then rebase only what goes dirty

A train of 11 approved PRs on one repository, all based on the default branch. 9 made
additive edits to the same three files (a shared test fixture, a shared feature test and a
config file). Every PR read CLEAN on its own; each merge could flip the next DIRTY.

**Rule:**
1. **Map overlap before ordering.** `gh pr diff <n> --name-only` per PR, count the shared
   files. PRs whose files nobody else touches go first, together in one leg; then the
   overlapping ones, one at a time.
2. **Pre-flight when overlap is heavy.** In a scratch worktree, stack the PRs locally in merge
   order (never push) and run the suite once. That surfaces every textual conflict and every
   semantic break (a duplicated fixture method, a parity test) before the first real merge.
3. **Rebase only what goes dirty, but re-run CI on every sibling a merge outdated.** After
   each merge, re-read `mergeStateStatus` / `mergeable_state` for the rest and rebase the ones
   that flipped to DIRTY, with `dtk:git-rebase-onto`. A sibling that stays `CLEAN` is NOT
   cleared by that: its green CI ran against the old base, and `CLEAN` only says git found no
   textual conflict. One PR renamed a class while a sibling added a new test helper that
   imported the old name; they shared no file, both were green and `CLEAN`, and the default
   branch went red the moment the second one landed. File overlap does not predict this. So
   before gating a remaining sibling, require a passing CI run on a head that contains the
   current base tip: rebase it as well (same script) just before its own gate and wait for its
   checks, unless a step-2 pre-flight already ran the full set, every sibling included,
   stacked in this exact merge order. Never rebase the whole set up front.
4. **Read the ruleset before promising approvals survive.**
   `gh api repos/<owner>/<repo>/rulesets/<id> --jq .rules`. With
   `dismiss_stale_reviews_on_push` and `require_last_push_approval` false, the author's
   force-pushed rebase keeps the approval.
   `require_extra_approval_for_unattributed_changes` covers only PRs Copilot opens without a
   human, not rebases.
5. **Native tools, and when they fit.** The **merge queue** needs a ruleset `merge_queue`
   rule, required checks and `merge_group:` in CI; it tests the default branch plus the PRs
   ahead but drops a conflicting PR rather than resolving it. If the repo has one,
   `gh pr merge` enqueues. **Native stacked PRs** (`gh extension install github/gh-stack`)
   need each PR to target the one below; merging the stack lands it bottom-up in one atomic
   operation. They fit when one reviewer lands the whole set; converting N independent PRs
   into a stack still resolves the same conflicts once. Neither resolves additive conflicts;
   they only change who clicks merge. Sources: docs.github.com "Managing a merge queue",
   docs.github.com "About stacked PRs".

## Absorbed

| Slug | Landed in |
|---|---|
| `gh-pr-checks-is-the-merge-gate-never-auto` | SKILL.md step 5 (read `gh pr checks` yourself; never `--auto`) |
| `verify-the-test-environment-mount-before-trusting-a-suite` | SKILL.md step 2 (assert the environment runs this worktree) |
| `keep-the-merge-in-the-orchestrator` | SKILL.md Orchestration (a boot-prompt prohibition is not a control; verify `mergedBy`) |
| `never-tell-a-dispatched-session-to-wait` | SKILL.md Orchestration |
| `re-triage-after-every-merge` | SKILL.md step 5 (re-read `mergeStateStatus`; serialize the unblocking item first) |
| `only-cr-blocks-a-merge-never-re-request-on-fft` | SKILL.md fix loop (read the prefixes; the dispatch prompt contract) |
| `rebase-onto-the-pr-own-base-never-assume-main` | SKILL.md triage (`baseRefName` column; a stack whose base has no PR is the user's decision) and step 3 |
| `delete-branch-closes-the-stacked-child-pr` | this file, and SKILL.md step 5 + Stacked merges (manual path) |
| `gh-pr-checks-is-stale-right-after-a-force-push` | this file, and SKILL.md step 5 (checks + `CLEAN`, separate calls) |
| `pin-the-merge-with-match-head-commit` | this file, and SKILL.md step 5 + Stacked merges |
| `stale-base-causes-the-conflict-storm` | this file |
| `a-failed-cd-runs-in-the-main-checkout` | this file |
| `union-breaks-at-the-hunk-boundary` | this file |
| `classify-the-conflict-code-unions-prose-does-not` | this file |
| `preflight-the-set-and-rebase-only-what-goes-dirty` | this file |
