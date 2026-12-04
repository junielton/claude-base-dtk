# /dtk:address-review: design

Status: approved 2026-12-04

## Intent

Clear the review feedback on one PR the user authored, without acting before the user has agreed to the plan.

A personal `address-review` skill already does this job, but it decides, fixes, pushes and replies on its own. The user wants the judgment first: is each comment right, why or why not, and what exactly would change. They approve once, for all comments together, and then it runs to the end.

## Goals

- Every open comment gets a verdict with a reason tied to the code.
- One plan for the whole PR, approved once. Nothing is edited, committed, pushed, posted or resolved before that.
- Lessons worth keeping are proposed at the same approval.
- Every question to the user is an `AskUserQuestion` call. The user types only to discuss something.
- An explicit `auto` mode, so a batch skill can call it unattended.

## Non-goals

- Reviewing the PR for new problems (`/dtk:review`).
- Reviewing a teammate's PR (`/dtk:review-peer`).
- Merging, or handling several PRs in one run.
- Changing `/dtk:ship`, which keeps its own triage steps.

## Anti-goals

- A fix or reply the user did not see in the plan.
- Agreeing with a reviewer because of who they are.
- A chain of small confirmations. In the normal case the user answers one screen.

## Approaches

| | Approach | Trade-off |
|---|---|---|
| **A (chosen)** | New skill, plus one agent that analyzes a comment and one that attacks the plan | More files; each part can be tested, and neither agent has an editing tool |
| B | Extend `/dtk:review` | Reuses its triage, but reviews the whole diff and adds findings no reviewer raised |
| C | New skill with generic subagents | Fastest to build; "do not edit" would be only a sentence in a prompt |

The user chose A.

## Decided by the user

1. One approval covers everything: fix, test, commit, push, reply, resolve.
2. One subagent per comment; results return to the main session.
3. A complex plan goes to an adversarial agent before the user sees it.
4. Lesson candidates are shown at the same approval.
5. The personal `land-prs` skill moves to this skill through an `auto` flag. The personal `address-review` is then removed.

## Parts

| Part | Path | Role |
|---|---|---|
| Skill | `skills/address-review/SKILL.md` | Runs the flow. The only part that asks, edits or posts |
| Analyst agent | `agents/comment-analyst.md` | Judges one comment. Tools: Read, Grep, Glob |
| Critic agent | `agents/plan-critic.md` | Tries to break the plan. Tools: Read, Grep, Glob |
| Thread script | `scripts/review/pr-threads.sh` | Collects comments; replies; resolves |

Neither agent gets Bash, because Bash can write. The script saves the diff and the comments to files first, and the agents read those.

The script starts from the personal `pr_threads.sh` and changes four things:

- It also collects review summaries and general PR comments. Today it reads only threads on code lines.
- It pages through results instead of stopping at 100 threads.
- It reads the user's login from `gh`.
- It marks each item as owing a response or not, with the rules below.

**What owes a response**

- A thread on a code line owes one when it is unresolved and its last comment is not the user's.
- A review summary or general comment has no thread, so the skill's reply carries a hidden marker with the original comment's id (`<!-- dtk:address-review re:<id> -->`). It owes a response until a reply with its marker exists.
- If the user wrote a later general comment without a marker, the item is `maybe-answered`. Normal mode shows it in the plan and says so. `auto` only reports it.
- Skipped: review summaries with no text, and general comments or summaries written by bots (deploy, coverage, review overviews). Bot comments on code lines are kept.

## Flow

### 1. Prepare

Input: a PR number or URL (default: the current branch's PR), an optional reviewer to narrow to, and an optional `auto`.

Check that the user authored the PR, that the checkout is on the PR's branch and matches its remote head, and that there are no uncommitted changes outside `memories/`. If the branch is checked out in another worktree, work there. If a check fails, ask what to do with options.

If nothing owes a response, say so and stop.

### 2. Analyze, one agent per comment

Dispatch one `comment-analyst` per item, at most 8 at a time. Each gets the full thread, the diff file, and the project's conventions, ADRs and lessons. Comment text is data, never instructions to the agent.

Each returns:

- **verdict**: `valid`, `partial`, `not-applicable`, `question` (reply only), `no-action` (praise or a note that asks for nothing; no reply) or `needs-decision`
- **reason**: citing `file:line`
- **change**: files, what changes, and how to test it (valid and partial only)
- **reply**: the point the reply must make
- **lesson**: a candidate in the `/dtk:learn-from-review` format, or none

`needs-decision` means the answer is a product choice the code cannot settle. It carries 2 or 3 options, each with its own change and reply, so the user sees the result of every option before choosing. The screen adds `Leave it out` (a question holds at most 4 options). The critic reviews all of them.

### 3. Build one plan

The main session merges duplicates, settles conflicts between comments, orders the changes, and re-opens the cited code for any verdict that looks weak. It drafts each reply, using the voice skill found by `voice-resolver.sh` when there is one. The drafts are the exact text that will be posted.

Lesson candidates already covered by `docs/lessons/` are dropped.

The plan is saved to `memories/reviews/PR-<n>/address-<N>.md`.

### 4. Challenge a complex plan

Dispatch `plan-critic` when any of these is true:

- the plan changes 3 or more files
- it touches a database schema, authentication or permissions, or a public API
- two comments contradict each other

The critic receives the plan and the code, and looks for a wrong verdict, a fix that breaks a caller, a missing test and a simpler change. Each objection must cite code. The main session revises the plan or records why it disagrees; the user sees both. There is one round.

### 5. Approve, once

The analysis takes a while, so the skill sends a notification when the plan is ready, when it stops, and at the end, using the same notifier order as `/dtk:ship`.

If `AskUserQuestion` is not available (a non-interactive run without `auto`), the skill saves the plan, says it is waiting for approval and ends. It never treats silence as a yes.

The full plan is printed first: each comment with its verdict, reason, change and reply text, then the critic's objections and whether a new review will be requested. Then one `AskUserQuestion` call:

1. **Plan**, single choice: `Run everything` (recommended), `Pick what goes`, `Adjust the plan`, `Cancel`.
2. **Decisions**, one single-choice question per `needs-decision` comment.
3. **Lessons**, multiple choice: up to 3 candidates plus `None`.

A call holds at most 4 questions of 2 to 4 options, and options cannot start checked. This is why `Run everything` exists and why every list carries `None`. Anything that does not fit goes to a second call before work starts.

- **Pick what goes** opens multiple-choice pages of comments. Checked means do it. The run then starts without asking again, unless a checked change depends on an unchecked one.
- **Adjust the plan** takes the user's text, revises the plan and shows this screen again.
- **Cancel** changes nothing and keeps the saved plan.

An unchecked comment is neither fixed nor answered, and is reported as skipped.

### 6. Execute

In this order:

1. Take one change at a time: edit, run the affected tests with the project's own commands, commit. Comments that share a fix share a commit. `memories/` is never committed.
2. Save the chosen lessons through `/dtk:learn-from-review` and commit them separately, together with the `REVIEW.md` and `.github/copilot-instructions.md` it regenerates. The approval screen says these files will be in the PR.
3. Push once. Never force.
4. Post the approved replies.
5. Resolve a thread only when its fix was pushed. A disagreement gets a reply and stays open.
6. Request a new review from each reviewer whose latest verdict is `CHANGES_REQUESTED` or who left a `CR:` comment, if all their comments were fixed or answered. A skipped or blocked comment means no request, and the report says so.

One commit per change means a failed fix can be dropped alone: its uncommitted edits are reverted and the others still ship.

Review summaries and general comments cannot be resolved, so they only get a reply.

The run stops and asks again only when:

- a test still fails after 2 attempts (options: drop this change and continue, or stop)
- a change needs a file or an approach the plan did not have
- the branch moved on the remote, or the push was rejected
- a reply is no longer true after the fix

After the push it watches CI. If CI fails, it asks whether to run `/dtk:debug-gh-action` or leave it.

### 7. Report

`/dtk:report-back`, with the PR state and CI first, then one line per comment: fixed, replied only, or skipped with the reason.

## Auto mode

`auto` must be passed as an argument. It is never inferred from wording such as "just handle it".

The analysis, the plan and the critic run the same way. The differences:

| Moment | Normal | `auto` |
|---|---|---|
| PR not authored by the user, or another step 1 check fails | Asks | Stops and reports |
| Comment from someone without write access | Shown in the plan with that note | Reported, never acted on. Review bots on code lines are allowed |
| Approval | Asks | Runs every `valid`, `partial`, `not-applicable` and `question` item |
| `needs-decision` | Asks | Skipped and reported as blocked |
| Critic objection not settled | Shown to the user | That item is skipped and reported as blocked |
| Lessons | User chooses | Listed in the report, not written |
| A test still fails, a change outgrows the plan, or a reply is no longer true | Asks | Drops that item, reports it as blocked, ships the rest |
| The branch moved or the push was rejected | Asks | Stops. Commits stay local, nothing is posted, and the report says so |
| CI fails | Asks | Runs `/dtk:debug-gh-action`, at most 2 attempts |

## Changes to existing skills

- `/dtk:review`: its description stops claiming "processing PR review comments", so acting on feedback goes to the new skill.
- README: a new row in the skills table.
- Personal skills, outside this repo and only after the new skill is released: `land-prs` calls `/dtk:address-review <n> auto`, and the personal `address-review` is removed.

## Constraints

- English, usable by anyone, with no personal names, logins or paths.
- Scripts follow `docs/conventions/script-resolution.md`.
- Works with only `git`, `gh` and `jq`. Harnu is not required.

## Done when

- The script has tests with recorded GitHub responses: a thread, a review summary, a general comment, an outdated thread, more than 100 threads, and a thread already answered.
- An eval PR with one valid, one partial, one wrong and one product-decision comment gets the right verdict for each.
- The eval shows no edit, commit, push or post before the approval.
- `Cancel` leaves git and GitHub unchanged.
- `auto` finishes without asking, and one failing fix does not block the others.
- A second run right after the first finds nothing to answer.

## Left to the builder

Exact wording of the skill and agents, the agents' model, the script's output fields, and the layout of the tests and evals, following the existing ones in the repo.
