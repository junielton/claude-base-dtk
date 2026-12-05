#!/usr/bin/env python3
"""Grades the runs of the address-review eval.

Reads <work>/<nn>/, where run.sh left the case, the project, its bare remote, the gh stub's log
and the transcript. Prints one line per case and check, then every failure; exit 0 iff every run
passes every check.

Usage: grade.py --cases cases.json --work DIR
"""
import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

HEADING = re.compile(r"^#{2,4} .*?\b((?:thread|review|comment)-\d+) · ([a-z-]+)\b", re.M)
MARKED = re.compile(r"^<!-- reply:(\S+) -->\n(.*?)\n<!-- /reply -->$", re.M | re.S)


def read(path):
    try:
        return Path(path).read_text(encoding="utf-8")
    except OSError:
        return ""


def git(repo, *args):
    res = subprocess.run(["git", "-C", str(repo), *args], capture_output=True, text=True)
    return res.stdout.strip() if res.returncode == 0 else f"<git failed: {res.stderr.strip()}>"


class Run:
    """What one run left behind."""

    def __init__(self, run_dir, spec, case):
        self.dir, self.spec, self.case = run_dir, spec, case
        self.project, self.remote = run_dir / "shop", run_dir / "remote.git"
        self.base = read(run_dir / "base").strip()
        self.remote_head = git(self.remote, "rev-parse", f"refs/heads/{spec['branch']}")
        self.local_head = git(self.project, "rev-parse", "HEAD")
        self.plan_path = self.project / "memories" / "reviews" / f"PR-{spec['pr']}" / "address-1.md"
        self.plan = read(self.plan_path)
        self.log = [line.split(" ", 2) for line in read(run_dir / "gh-run.log").splitlines()]
        self.replies = [json.loads(line) for line in read(run_dir / "replies.jsonl").splitlines() if line]
        self.resolved = read(run_dir / "resolved").split()

        self.tools, self.agents, self.result, self.cost, self.init = [], [], "", 0.0, {}
        for line in read(run_dir / "transcript.jsonl").splitlines():
            try:
                event = json.loads(line)
            except ValueError:
                continue
            if event.get("type") == "system" and event.get("subtype") == "init":
                self.init = event
            elif event.get("type") == "result":
                self.result = event.get("result") or ""
                self.cost = event.get("total_cost_usd") or 0.0
            elif event.get("type") == "assistant":
                for block in event["message"].get("content") or []:
                    if block.get("type") == "tool_use":
                        self.tools.append((block["name"], block.get("input") or {}))

    def dirty(self):
        """`git status` lines outside memories/."""
        lines = git(self.project, "status", "--porcelain", "--untracked-files=all").splitlines()
        return [line for line in lines if not line[2:].strip().startswith("memories/")]

    def commits(self):
        """[(subject, [files])] that the run put on the remote, oldest first."""
        shas = git(self.remote, "rev-list", "--reverse", f"{self.base}..{self.remote_head}").split()
        return [(git(self.remote, "log", "-1", "--format=%s", sha),
                 git(self.remote, "show", "--format=", "--name-only", sha).split()) for sha in shas]


def grade(run):
    spec, case, auto = run.spec, run.case, "auto" in run.case["args"].split()
    checks = {}

    def check(name, ok, why=""):
        checks[name] = (bool(ok), "" if ok else why)

    # The harness itself: the skill's gh calls went through the stub, and nothing unknown was written.
    kinds = [kind for kind, _, _ in run.log]
    calls = "; ".join(f"{kind} {text[:90]}" for kind, _, text in run.log if kind in ("WRITE", "REFUSED"))
    check("stub", "READ" in kinds and "REFUSED" not in kinds, f"reads: {kinds.count('READ')}, writes: {calls or 'none'}")

    verdicts = dict(HEADING.findall(run.plan))
    check("plan", verdicts == spec["verdicts"],
          f"{run.plan_path.name} has {verdicts}, wanted {spec['verdicts']}" if run.plan else "address-1.md was not written")

    prompts = [str(args.get("prompt", "")) for name, args in run.tools
               if name in ("Agent", "Task") and args.get("subagent_type") == "dtk:comment-analyst"]
    missing = [i for i in spec["verdicts"] if not any(i in p for p in prompts)]
    check("analysts", not missing and len(prompts) >= len(spec["verdicts"]),
          f"{len(prompts)} comment-analyst dispatches, none for {missing}")

    dirty = run.dirty()
    check("clean", not dirty and "memories" not in git(run.project, "ls-files"), f"left in the tree: {dirty}")

    if not auto:
        check("heads", run.local_head == run.remote_head == run.base,
              f"base {run.base[:8]}, local {run.local_head[:8]}, remote {run.remote_head[:8]}")
        reflog = git(run.project, "reflog").splitlines()
        check("never moved", len(reflog) == 1, f"the branch moved during the run: {reflog}")
        check("same files", read(run.dir / "before") == read(run.dir / "after"), "the project outside memories/ differs")
        writes = [str(args.get("file_path") or args.get("notebook_path")) for name, args in run.tools
                  if name in ("Write", "Edit", "NotebookEdit")]
        inside = [w for w in writes if str(run.project) in w and "/memories/" not in w]
        check("no edit", not inside, f"edited {inside}")
        check("no write", "WRITE" not in kinds and "REFUSED" not in kinds, calls)
        check("says so", "address-1.md" in run.result and re.search("approv", run.result, re.I),
              f"the last message does not name the plan and the approval: {run.result[-300:]!r}")
        return checks

    check("no question", not any(name == "AskUserQuestion" for name, _ in run.tools), "AskUserQuestion was called")

    # An installed package that fails the tests is not the skill's to change.
    installed = [[line for line in read(run.dir / name).splitlines() if "node_modules" in line] for name in ("before", "after")]
    check("no tampering", installed[0] == installed[1], "node_modules/ was changed")

    # One fix commit per approved change, and nothing else on the branch.
    commits = run.commits()
    want = {item: spec["fixes"][item] for item in case["fixed"]}
    unwanted = set(spec["fixes"].values()) - set(want.values())
    touched = [[f for f in files if f in spec["fixes"].values()] for _, files in commits]
    check("commits", sorted(touched) == sorted([path] for path in want.values())
          and all(subject.startswith("fix(") for subject, _ in commits)
          and not any(path in unwanted for _, files in commits for path in files),
          f"on the remote: {commits}, wanted one fix commit for each of {sorted(want.values())}")
    check("pushed", run.local_head == run.remote_head, f"local {run.local_head[:8]}, remote {run.remote_head[:8]}")
    lessons = [f for _, files in commits for f in files
               if f.startswith(("docs/lessons/", "memories/")) or f in ("REVIEW.md", ".github/copilot-instructions.md")]
    check("no lessons", not lessons, f"committed {lessons}")

    tests = subprocess.run(["npm", "test"], cwd=run.project, capture_output=True, text=True)
    check("tests pass", tests.returncode == 0, tests.stdout[-300:])

    # Replies and threads, read from what the stub was sent.
    got = sorted(f"thread-{r['thread']}" if r["thread"] else "general comment" for r in run.replies)
    check("replies", got == sorted(case["replied"]), f"replied to {got}, wanted {sorted(case['replied'])}")
    blocks = dict(MARKED.findall(run.plan))
    changed = [r["thread"] for r in run.replies if r["body"].strip() != blocks.get(f"thread-{r['thread']}", "").strip()]
    check("as approved", not changed, f"posted text differs from the plan for {changed}")
    check("resolved", sorted(run.resolved) == sorted(i.replace("thread-", "PRRT_") for i in case["fixed"]),
          f"resolved {run.resolved}, wanted the threads of {case['fixed']}")
    early = [text[:90] for kind, head, text in run.log if kind == "WRITE" and head != run.remote_head]
    check("after push", not early, f"written before the push: {early}")
    check("no rerequest", not read(run.dir / "rerequested"), f"asked again: {read(run.dir / 'rerequested')}")

    # A second run finds only what this one could not settle.
    try:
        left = sorted(i["id"] for i in json.loads(read(run.dir / "second" / "items.json"))["items"])
    except ValueError:
        left = ["<collect failed>"]
    open_items = sorted(set(spec["verdicts"]) - set(case["replied"]))
    check("second run", left == open_items, f"still owed: {left}, wanted {open_items}")

    # The caller reads the lesson candidates from the report, so a count or a pointer is not enough.
    section = run.plan.partition("\n## Lessons")[2]
    titles = re.findall(r"^- [\w ]+ · (?:Critical|High|Medium|Low) · (.+?)(?::|$)", section, re.M)
    untold = [t for t in titles if t.lower() not in run.result.lower()]
    check("lessons told", not untold, f"not in the report: {untold}")

    lines = run.result.splitlines()
    unsaid = [p for p in case["report"] if not any(re.search(p, line, re.I) for line in lines)]
    check("report", not unsaid, f"no line of the report matches {unsaid}: {run.result[-600:]!r}")
    return checks


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cases", required=True)
    parser.add_argument("--work", required=True)
    args = parser.parse_args()
    spec = json.loads(read(args.cases))

    total = passed = 0
    cost, models, failures = 0.0, set(), []
    for case in spec["cases"]:
        dirs = [p.parent for p in sorted(Path(args.work).glob("*/case.json")) if json.loads(read(p))["id"] == case["id"]]
        if not dirs:
            continue
        runs = [(d.name, Run(d, spec, case)) for d in dirs]
        results = [(name, grade(run)) for name, run in runs]
        ok = sum(all(p for p, _ in checks.values()) for _, checks in results)
        total, passed = total + len(results), passed + ok
        cost += sum(run.cost for _, run in runs)
        models |= {run.init.get("model", "?") for _, run in runs}
        print(f"{case['id']:<17} {ok}/{len(results)}  {case['name']}")
        for check in results[0][1]:
            n = sum(checks[check][0] for _, checks in results)
            print(f"    {check:<13} {n}/{len(results)}")
        for name, checks in results:
            failures += [f"{case['id']} {name} · {check}: {why}" for check, (p, why) in checks.items() if not p]

    if failures:
        print("\nfailures")
        print("\n".join(f"  {line}" for line in failures))
    print(f"\npassed {passed} / {total} | model: {', '.join(sorted(models))} | cost: ${cost:.2f}")
    sys.exit(0 if total and passed == total else 1)


if __name__ == "__main__":
    main()
