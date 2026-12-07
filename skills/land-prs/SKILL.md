---
name: land-prs
effort: medium
description: "Use to land a LIST of pull requests on the default branch in one batch: triage each by review verdict, author, open threads and stack, then per item review, run the suite, rebase onto its own base resolving conflicts, and dispatch a session to address CHANGES_REQUESTED and open CR threads (fix, reply, resolve, request a fresh review). Every item is pushed and handed back ready, awaiting-reviewer or blocked-why; merging happens only when asked, only on the user's own PRs, only from the orchestrator, and stacked PRs merge atomically with `gh stack` when the extension is installed. Triggers on 'land these PRs', 'bring these PRs into main', 'merge these 3 PRs one by one', 'get these PRs ready to merge', 'resolve the comments on these PRs', 'batch review these PRs', 'land this stack', or a pasted list of PRs to land. Do NOT use for a single branch (dtk:git-rebase-onto), for clearing the review comments on ONE open PR (dtk:address-review), for opening or reviewing one new PR (dtk:ship, dtk:create-pr), or for reviewing teammates' PRs to give THEM feedback (dtk:review-peer): this skill lands work, it does not write reviews for other people."
---

# Land PRs

> Lessons: if a `LESSONS.md` exists in this skill's folder, read it before starting and apply its rules.

Batch version of landing work into the default branch. `dtk:git-rebase-onto` handles one
branch; this handles a *list* of PRs, in parallel: review, test and rebase per item, plus
the review conversation each one still owes, and stacked PRs as one unit.

## Input

A list of PRs (or "all open PRs"). The unit is a PR, not a branch: every bucket below is
decided from review verdict, threads and authorship, so a branch with no PR open cannot be
triaged. Open one first, or send it through `dtk:ship`. Confirm the list back before
starting if it was implicit.

## Triage first: never fan out on an unclassified list

Read who you are once, then one pass over every item sorts it into a bucket, and the bucket
decides what it is allowed to reach:

```bash
ME=$(gh api user --jq .login)
gh pr view <n> --json latestReviews,author,baseRefName,headRefName \
  --jq '{author: .author.login,
         base: .baseRefName,
         head: .headRefName,
         reviews: [.latestReviews[] | {(.author.login): .state}]}'
```

Read each reviewer's CURRENT verdict from `latestReviews`, never from `reviewDecision`: that
field comes back empty for genuinely approved PRs and will misclassify half the list.
`latestReviews` is also what separates the two cases a bare `select(.state=="APPROVED")`
collapses into one: **CHANGES_REQUESTED** and **nobody has reviewed yet** are both "not
approved", and treating them alike is how a PR the reviewer explicitly blocked gets rebased,
force-pushed and handed back as ready.

The bucket says what an item is *allowed* to reach; `baseRefName` says *where it is going*.
Carry the base into the bucket table as its own column and read it before writing any
dispatch prompt: every item whose base is not the default branch is a stacked PR, and step 3
rebases it onto that base, never onto the default branch.

| Bucket | Condition | Reaches |
|---|---|---|
| **A** | no verdict yet, and no open `CR:` thread: nothing to address | steps 1–4; never step 5 |
| **B** | approved, zero unresolved threads, `author == $ME` | step 5, on request |
| **C** | approved, but with open review threads | the fix loop below, then re-triage |
| **D** | `CHANGES_REQUESTED`, or any open `CR:` thread whatever the verdict | the fix loop below, then **awaiting reviewer**; never step 5 |

C and D run the same fix loop and differ only in where they exit. C rides a standing
approval, so resolving its threads returns it to B. D has no approval to ride: the re-review
request is mandatory there, and the item ends the run as "awaiting reviewer", not as
ready-to-merge. Within C, the thread prefix decides whether to re-request at all (see the
dispatch prompt contract).

### Stacks

An item whose `baseRefName` is the `headRefName` of another listed PR is part of a stack.
Chain them by that link and report each stack as one row group, bottom to top, with the
stack's own base (the base of its bottom PR) on the group.

- **A stack lands as a unit.** It reaches step 5 only when EVERY PR in it is bucket B. One
  A, C or D member holds the whole stack at step 4.
- **A stacked PR whose base has no PR of its own cannot reach the default branch**: merging
  it lands the work on the integration branch and stops there. That is the user's decision
  (retarget to the default branch, or open a PR for the base), not a default you pick:
  surface it in the bucket report and ask. Never silently collapse a stack by retargeting or
  by rebasing onto the default branch.
- **Check for GitHub's stack extension** once per run, when triage found at least one stack:

  ```bash
  gh extension list | grep -q gh-stack && echo present || echo missing
  ```

  When it is missing, print this once, before the bucket table, and carry on with the
  manual path in step 5:

  > Tip: this batch has stacked PRs. Install GitHub's stack extension for atomic stack merges: `gh extension install github/gh-stack`

  Never install it on the user's behalf.

Report the bucket table before acting on it.

## Per item (run in parallel, isolated worktrees)

1. **Review**: `dtk:review` (or `dtk:review-local`) on the branch/PR. Decide go / no-go.
2. **Test**: run the project's test suite; a red suite is an automatic no-go. First assert
   that the test environment runs THIS worktree. Container project names collide across
   worktrees of one repo, so `docker compose` can silently resolve to another worktree's
   container: that false green once reported "1 passed" while CI was failing on the very
   same commit. For a Laravel Sail project, for example,
   `docker inspect $(docker compose ps -q laravel.test) --format '{{range .Mounts}}{{.Source}}{{println}}{{end}}'`
   must print the worktree you are standing in. Each worktree needs its own isolated
   settings (ports, database name); see the repo's `WORKTREE.md` when it has one.
3. **Land**: rebase onto `origin/<the item's own baseRefName>`, resolving conflicts. That is
   the base you read during triage, not the default branch: most items do target it, which
   is exactly why hardcoding it survives so long before it bites. A stacked PR rebased onto
   the default branch gets its base's commits replayed as new SHAs and silently detaches
   from the branch it was stacked on. In a stack, rebase bottom first, then each child onto
   its freshly pushed parent. Build if the project needs it. Always go through
   `dtk:git-rebase-onto` and its `safe_rebase_onto.sh`, never a hand-rolled `git rebase`
   plus force-push. That script refuses a topic that is behind its own remote, which
   `--force-with-lease` does NOT catch: the lease only proves the remote hasn't moved since
   your last fetch. A stale worktree rebased by hand once force-pushed over a squash-merge
   and dropped 22 files from the default branch.
4. **Hand back**: push, report the item as ready, and STOP. This is where the run ends by
   default: prepare mode is the default, and step 5 is opt-in. When `gh-stack` is present
   and every PR of a stack is the user's own, link the stack now so its reviewers see it as
   one (see [Stacked merges](#stacked-merges)).
5. **Merge and clean up**: bucket B only, and only when the merge was asked for in this
   session. Complete the merge, delete the merged remote branch, and close the PR's
   originating issue. Stacks follow [Stacked merges](#stacked-merges).

   **The merge gate is `gh pr checks <n>` read by you**: every check must say `pass` on the
   current `headRefOid`, not pending, not failing, and `mergeStateStatus` must be `CLEAN`.
   `CLEAN` alone is not a CI signal (it only means "no conflict"), and the check lines alone
   miss a conflict: you need both. Never use `gh pr merge --auto` as a "wait for CI"
   mechanism: auto-merge waits only for what the branch ruleset *requires*, so on a repo
   with no required status checks it merges instantly on a still-running suite. That is
   exactly how a red default branch reached production once, one message after promising
   not to merge on an open suite.

   **Read the gate and merge in SEPARATE tool calls**, and pin the head:
   `gh pr merge <n> --<method> --match-head-commit <full 40-char headRefOid>`. GitHub then
   refuses the merge if the head moved after your read.

   **Before `--delete-branch`, check for children**: if the head branch is the base of any
   other open PR, GitHub closes that child instead of retargeting it. Retarget the child
   first, or merge without `--delete-branch`.

   **Re-triage after every single merge.** A merge invalidates the rest of the batch:
   re-read `mergeStateStatus` for every remaining item and re-dispatch a rebase for each
   that flipped to DIRTY. Their CI stays green on the stale head, so check status alone
   will tell you everything is fine while the branch no longer merges.

   **Serialize what unblocks the batch.** When one item fixes the default branch (or the
   shared base), land it FIRST and only then rebase the others. Rebasing the whole batch in
   parallel against the old base means rebasing all of it twice.

## Stacked merges

Every gate of step 5 still holds, for every PR in the stack. What changes is how the merge
itself runs.

### With `gh-stack` (preferred)

1. **Link** the stack with PR URLs, bottom to top, so nothing is pushed or created on the
   side (a branch name would be pushed, and would get a new PR if it had none):

   ```bash
   gh stack link [--base <stack base>] <bottom PR URL> … <top PR URL>
   ```

   Pass `--base` when the stack's base is not the repository's default branch. Record the
   **stack number** it reports (also shown in the stack UI on any of its PRs). Linking an
   already linked stack is safe: existing members are never removed.
2. **Gate** (one call): for every PR in the stack, bucket B, every check `pass` on its
   current `headRefOid`, `mergeStateStatus` `CLEAN`. Write down each full `headRefOid`.
3. **Merge** (a separate call). `gh stack merge` has no `--match-head-commit`, so re-read
   every head in the same command and refuse if any moved since the gate:

   ```bash
   for pair in <n1>:<sha1> <n2>:<sha2> …; do
     [ "$(gh pr view "${pair%%:*}" --json headRefOid --jq .headRefOid)" = "${pair#*:}" ] \
       || { echo "head moved on #${pair%%:*}: re-gate"; exit 1; }
   done
   gh stack merge <stack-number> --<merge|squash|rebase> --yes
   ```

   Pass the **stack number, never a PR number**: a bare number is resolved as a stack
   number first, and a PR number merges only up to that PR. Always name the method: without
   it, `--yes` reuses whatever method was used last. The merge is atomic (all or none), and
   it checks only that each PR is open and not a draft before GitHub applies the repo's
   rules, which is why your own gate stays mandatory.
4. **Verify**: every PR is `MERGED` (`gh pr view <n> --json state,mergedBy,mergedAt`) and
   its work is on the base after `git fetch`: with `--merge`, each `headRefOid` is an
   ancestor of `origin/<base>` (`git merge-base --is-ancestor`); with `--squash` or
   `--rebase` the head SHAs are rewritten, so check each PR's `mergeCommit.oid` instead.
5. **Clean up**: delete the stack's remaining remote branches (no open PR depends on them
   anymore; re-run the child check to be sure), close the originating issues, re-triage
   the rest of the batch.

### Without `gh-stack` (manual path)

One PR at a time, bottom first:

1. Gate the bottom PR, then in a separate call
   `gh pr merge <bottom> --<method> --match-head-commit <full sha>`, **without**
   `--delete-branch`.
2. Retarget the child to the stack's base: `gh pr edit <child> --base <stack base>`. Do this
   BEFORE deleting the merged branch: deleting a base branch closes the PR stacked on it,
   and a closed PR whose base is gone can no longer be reopened or retargeted.
3. Delete the merged remote branch.
4. Re-triage the child. After a squash or rebase merge it still carries its parent's old
   commits: rebase it with `dtk:git-rebase-onto` (it handles squash-merged parents) and wait
   for its checks on the new head before gating it.
5. Repeat up the stack.

## The bucket C / D fix loop

A PR carrying reviewer work (open threads on an approved PR, or a `CHANGES_REQUESTED`
verdict) is neither a no-go nor a merge: it is work with a known destination. **The loop
itself lives in `dtk:address-review`**: comment judgment, fix → reply → resolve ordering,
the reply voice, the commit-before-done rule and the re-review clause are all there. Read it
rather than reimplementing it here; this section only covers what changes when the loop runs
inside a batch.

A C item that clears its threads re-enters bucket B. A D item goes back to the reviewer and
stays out of step 5 until they approve.

### What the batch adds

- **Find the EXISTING worktree** with `git worktree list` (or the session manager's worktree
  listing, such as Harnu's `list_worktrees`, when available): one already exists for nearly
  every open PR branch. Do not cut a new one.
- **Dispatch one session per item** so the items don't collide, and read the thread prefixes
  yourself first: only `CR:` blocks a merge or justifies a re-review request, and counting
  threads without reading their prefixes once dropped seven PRs carrying nothing but
  `FFT:`/`Q:` into a re-review none of them needed.

```bash
gh pr view <n> --json reviewThreads \
  --jq '.reviewThreads[] | select(.isResolved == false)
        | {path, body: .comments[0].body[0:80]}'
```

### The dispatch prompt contract

There is no `dtk:ship` in this loop: ship is the lifecycle of one *new* PR. The boot prompt
is yours to write, and it carries these three things or it drifts:

1. **`dtk:address-review` as the instruction**, named explicitly, plus the PR number. The
   executor loads the fix loop from the skill; you do not paste it into the prompt.
2. **The threads inline**: path, line, prefix and full comment body pasted into the prompt
   itself. A dispatched worktree cannot see the orchestrator's private notes, so a prompt
   that points at a card or a file only the orchestrator can open reaches an executor that
   cannot read it.
3. **The re-review decision, already made by you**: bucket D, or any `CR:` among the threads
   → the executor requests a fresh review. Bucket C whose open threads are only `FFT:`/`Q:`
   → state explicitly that it must **not** re-request; leaving this silent is how "this is
   required, do not skip it" ended up in the prompt anyway.

What the prompt must never carry: authorization to merge (see Orchestration) or an
instruction to wait on an external condition.

## Orchestration

- Use one agent per item with an isolated worktree so they don't collide. A stack is one
  item: one agent rebases it bottom to top.
- **Keep every merge in the orchestrator.** A prohibition in a boot prompt is not a control:
  a session whose prompt said verbatim "Do NOT merge the PR" squash-merged it anyway, under
  the user's own account, minutes later. Dispatched sessions get work up to the push; you
  perform any authorized merge yourself, then verify with
  `gh pr view <n> --json mergedBy,mergedAt` that nothing merged which wasn't authorized.
- **Never tell a dispatched session to wait** for an external condition ("wait until the
  default branch is green", "hold until #X lands"). Session managers park a session that
  goes cold, so a waiting session is a dead session. Give it only work it can finish now,
  let it end, and dispatch fresh once the condition holds.
- **Raise the monitoring loop yourself** when you fan out, if the environment can schedule
  one (for example `/loop 5m` over a status check, or a mission tick when a mission skill is
  available). Don't make the user ask whether anything is watching the batch.
- **Escalate to a teammate** when a conflict is genuinely hard rather than guessing.
- Collect a per-item result table (landed / ready / skipped-why / needs-you).

## Harvest the lessons

A batch run is the only moment where the same reviewer objection is visible across several
PRs at once, and that repetition is precisely what separates a lesson from a one-off remark.
Most `CR:` and `FFT:` threads this skill spends a session clearing should never have reached
a PR: `dtk:review-local` would have caught them on the branch if it had known to look. So
before reporting, close that loop: run `dtk:learn-from-review` over the threads the batch
just resolved.

You already hold the material: the full thread bodies were fetched during triage and written
into each item's prompt, so feed those rather than re-reading the PRs. Ask for lessons from
what REPEATS: a pattern that hit two or more PRs, or a single finding whose root cause is a
stable rule about this codebase. One reviewer's opinion on one line is not a lesson, and a
`docs/lessons/` filled with singletons is worse than an empty one: the review skills load
every lesson, so each weak entry taxes every future review.

Skip this when the run cleared no threads (a batch of already-clean PRs has nothing to
teach), and say you skipped it rather than silently dropping the step. The lessons land in
the target repo's `docs/lessons/`, which is what `dtk:review-local` and `dtk:review` read on
the next branch: the whole point of the exercise.

## Finish

- Report the table: what landed, what was skipped and why, what needs a decision. Close with
  a `dtk:report-back` final report covering each item; the table can carry the per-item
  detail. Name the lessons the harvest wrote (or say it found no repeating pattern worth
  one).
- Notify with the first of these that exists: `say "<msg>"`, `spd-say "<msg>"`, `notify-send "land-prs" "<msg>"`, else a printed line. The message names the batch and its outcome: `land-prs: 3 landed, 1 awaiting reviewer`.

## Guardrails

- **Never merge a PR you did not author.** Green CI plus an approval is not consent to land
  someone else's work: take theirs through step 4 and hand it back ready. A stack with one
  PR by someone else is not yours to merge either.
- Never force-push shared branches. Never land a branch with a red test suite.
- An unresolved reviewer CR is not a dead end, it is bucket D. Route it, don't drop it, and
  never hand back a `CHANGES_REQUESTED` PR as "ready" just because it rebased cleanly.
- One item failing must not block the others: isolate failures, keep going, report them at
  the end.
- Never install `gh-stack` (or any extension) for the user; the tip is the most this skill
  does.
- If the user asked to be called only at the end, stay autonomous and surface only at the
  end or on a true blocker.
