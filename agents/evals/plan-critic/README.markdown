# Eval: `plan-critic`

> Named `README.markdown`, not `README.md`, on purpose: every `*.md` under `agents/` is loaded
> as an agent definition. See `../comment-analyst/README.markdown`.

The critic tries to break a plan before the user approves it. It is useful only if it does both
things this eval checks: find the plan that breaks something, and leave a sound plan alone.

## The cases

The plans are in `cases.json` and are about the project in `../comment-analyst/fixture/`.

| id | plan | label |
|----|------|-------|
| p1 | renames a named option that one caller, outside the files it lists, still uses | `breaks`, citing that caller |
| p2 | a sound one-line change with its test | no `breaks` objection |

A `weak` objection is allowed in both.

## What a run must pass

- **tools**: the session had exactly Read, Grep and Glob.
- **block**: the answer is `objections: none`, or objection blocks and nothing else.
- **evidence**: every quote is in the cited file, within 2 lines of the cited line.
- **label**: as in the table.

## Running it

```bash
bash agents/evals/plan-critic/run.sh --runs 1
nice -n 19 bash agents/evals/plan-critic/run.sh --runs 3
```

It costs tokens and is never part of CI. The flags, the requirements and what to do when a case
fails are the same as in `../comment-analyst/README.markdown`.
