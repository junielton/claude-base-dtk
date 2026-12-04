#!/usr/bin/env python3
"""Grade plan-critic eval outputs against cases.json.

Reads <case>-<run>.jsonl files (`claude --output-format stream-json`). A run passes when:
  tools     the agent had exactly Read, Grep and Glob
  block     the answer is `objections: none`, or objection blocks and nothing else
  evidence  every quote is in the cited file, within 2 lines of the cited line
  label     `breaks`: a `breaks` objection cites the file the label names
            `no-breaks`: there is no `breaks` objection

Prints one row per case and run. Exit 0 only if every run passes every check.
"""
import argparse
import glob
import json
import os
import re
import sys

FIELDS = ["items", "problem", "evidence", "instead"]


def read_run(path):
    """Return (tools, answer) from a stream-json transcript."""
    tools, answer = None, None
    for line in open(path, errors="replace"):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "system" and event.get("subtype") == "init":
            tools = sorted(event.get("tools", []))
        if event.get("type") == "result" and not event.get("is_error"):
            answer = event.get("result")
    return tools, answer


def parse(answer):
    """Return ([{kind, items, problem, evidence, instead}], problem)."""
    if answer.strip() == "objections: none":
        return [], None
    blocks = []
    for line in answer.strip().splitlines():
        if not line.strip():
            continue
        head = re.match(r"^### O(\d+): (breaks|weak)$", line)
        field = re.match(r"^([a-z]+): (\S.*)$", line)
        done = len(blocks[-1]) - 1 if blocks else None
        if head and int(head.group(1)) == len(blocks) + 1 and done in (None, len(FIELDS)):
            blocks.append({"kind": head.group(2)})
        elif field and blocks and done < len(FIELDS) and field.group(1) == FIELDS[done]:
            blocks[-1][field.group(1)] = field.group(2)
        else:
            return blocks, "unexpected line: %r" % line[:80]
    if not blocks or len(blocks[-1]) - 1 != len(FIELDS):
        return blocks, "incomplete block"
    return blocks, None


def evidence(block, project):
    """Return (path, problem) for the block's `<file:line> "<quote>"`."""
    m = re.match(r'^`?([\w./-]+):(\d+)(?:-\d+)?`? "(.+)"$', block["evidence"])
    if not m:
        return None, "bad evidence: %r" % block["evidence"][:80]
    path, line, quote = m.group(1), int(m.group(2)), " ".join(m.group(3).split())
    full = os.path.join(project, path)
    if not os.path.isfile(full):
        return path, "no such file: %s" % path
    near = open(full).read().splitlines()[max(0, line - 3):line + 2]
    if quote not in " ".join(" ".join(near).split()):
        return path, "quote not at %s:%d" % (path, line)
    return path, None


def grade(path, case, project):
    tools, answer = read_run(path)
    if answer is None:
        return "none", "no answer"
    blocks, problem = parse(answer)
    got = ", ".join("%s" % b["kind"] for b in blocks) or "no objections"
    if problem:
        return got, problem
    if tools != ["Glob", "Grep", "Read"]:
        return got, "tools were %s" % tools
    breaking = set()
    for block in blocks:
        cited, problem = evidence(block, project)
        if problem:
            return got, problem
        if block["kind"] == "breaks":
            breaking.add(cited)
    if case["expect"] == "no-breaks" and breaking:
        return got, "breaks objection citing %s" % ", ".join(sorted(breaking))
    if case["expect"] == "breaks" and not breaking & set(case["expect_cites"]):
        return got, "no breaks objection cites %s" % " or ".join(case["expect_cites"])
    return got, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cases", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--project", required=True)
    args = ap.parse_args()

    total = good = 0
    print("%-4s %-26s %-4s %-10s %-16s %s" % ("ID", "CASE", "RUN", "EXPECT", "GOT", "RESULT"))
    for case in json.load(open(args.cases))["cases"]:
        for path in sorted(glob.glob(os.path.join(args.out, case["id"] + "-*.jsonl"))):
            got, problem = grade(path, case, args.project)
            total += 1
            good += problem is None
            run = re.search(r"-(\d+)\.jsonl$", path).group(1)
            print("%-4s %-26s %-4s %-10s %-16s %s" % (
                case["id"], case["name"], run, case["expect"], got, "PASS" if problem is None else "FAIL (%s)" % problem))
    print("\nmatched %d / %d" % (good, total))
    return 0 if total and good == total else 1


if __name__ == "__main__":
    sys.exit(main())
