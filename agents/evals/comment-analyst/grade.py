#!/usr/bin/env python3
"""Grade comment-analyst eval outputs against cases.json.

Reads <case>-<run>.jsonl files (`claude --output-format stream-json`). A run passes when:
  tools    the agent had exactly Read, Grep and Glob
  block    the answer is the output block and nothing else, filled as its verdict asks
  verdict  it matches the label
  cites    every file:line in the answer exists, in a file the agent opened (the diff's line
           numbers are not the file's), and the reason cites what the label needs
  files    every path to change is a file, not a directory

Prints one row per case and run. Exit 0 only if every run passes every check.
"""
import argparse
import glob
import json
import os
import re
import sys

FIELDS = ["item", "verdict", "reason", "files", "change", "test", "reply", "options", "lesson"]
CATEGORIES = {"security", "code patterns", "qa", "performance", "framework", "testing", "frontend"}
SEVERITIES = {"critical", "high", "medium", "low"}
# Which fields each verdict fills. The others must be a dash.
FILLED = {
    "valid": {"files", "change", "test", "reply"},
    "partial": {"files", "change", "test", "reply"},
    "not-applicable": {"reply"},
    "question": {"reply"},
    "no-action": set(),
    "needs-decision": {"options"},
}
OPTION = re.compile(r"^- \S.* · files: \S.* · change: \S.* · test: \S.* · reply: \S.*$")
CITE = re.compile(r"([\w./-]+\.\w+):(\d+)")


def read_run(path):
    """Return (tools, answer, seen) from a stream-json transcript.

    seen is ({paths read or searched alone}, text of every Grep result).
    """
    tools, answer, opened, greps, found = None, None, set(), set(), []
    for line in open(path, errors="replace"):
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("type") == "system" and event.get("subtype") == "init":
            tools = sorted(event.get("tools", []))
        if event.get("type") == "result" and not event.get("is_error"):
            answer = event.get("result")
        for part in (event.get("message") or {}).get("content") or []:
            if not isinstance(part, dict):
                continue
            if part.get("type") == "tool_use":
                opened.add(part["input"].get("file_path") or part["input"].get("path"))
                if part["name"] == "Grep":
                    greps.add(part["id"])
            elif part.get("type") == "tool_result" and part.get("tool_use_id") in greps:
                found.append(str(part.get("content")))
    return tools, answer, (opened, "\n".join(found))


def parse(answer):
    """Return ({field: value}, [option lines], problem). Every field is one line, in order."""
    fields, options = {}, []
    for line in answer.strip().splitlines():
        m = re.match(r"^([a-z]+):(?: (.*))?$", line)
        if m and len(fields) < len(FIELDS) and m.group(1) == FIELDS[len(fields)]:
            fields[m.group(1)] = (m.group(2) or "").strip()
        elif line.startswith("- ") and list(fields)[-1:] == ["options"]:
            options.append(line)
        else:
            return fields, options, "unexpected line: %r" % line[:80]
    missing = [f for f in FIELDS if f not in fields]
    return fields, options, "missing: %s" % ", ".join(missing) if missing else None


def block_problem(fields, options, item_id):
    if fields["item"] != item_id:
        return "item is %r" % fields["item"]
    verdict = fields["verdict"]
    if verdict not in FILLED:
        return "unknown verdict %r" % verdict
    if fields["reason"] in ("", "—"):
        return "no reason"
    for name in ("files", "change", "test", "reply"):
        filled = fields[name] not in ("", "—")
        if filled != (name in FILLED[verdict]):
            return "%s must %sbe filled for %s" % (name, "" if name in FILLED[verdict] else "not ", verdict)
    if verdict == "needs-decision":
        if fields["options"] or not 2 <= len(options) <= 3:
            return "needs 2 or 3 options, got %d" % len(options)
        bad = [o for o in options if not OPTION.match(o)]
        if bad:
            return "bad option: %r" % bad[0][:80]
    elif fields["options"] != "—" or options:
        return "options on %s" % verdict
    if fields["lesson"] != "—":
        parts = [p.strip() for p in fields["lesson"].split(" · ", 3)]
        if verdict not in ("valid", "partial"):
            return "lesson on %s" % verdict
        if len(parts) != 4 or parts[0].lower() not in CATEGORIES or parts[1].lower() not in SEVERITIES:
            return "bad lesson: %r" % fields["lesson"][:80]
    return None


def cites_problem(answer, fields, case, project, seen):
    opened, found = seen
    for path, line in CITE.findall(answer):
        full = os.path.join(project, path)
        if not os.path.isfile(full) or not 1 <= int(line) <= len(open(full).readlines()):
            return "no such line: %s:%s" % (path, line)
        if not {full, path} & opened and "%s:%s:" % (path, line) not in found:
            return "cites %s:%s without opening it" % (path, line)
    cited = {path for path, _ in CITE.findall(fields["reason"])}
    wanted = case.get("expect_cites", [])
    if wanted and not cited & set(wanted):
        return "reason cites %s, not %s" % (", ".join(sorted(cited)) or "nothing", " or ".join(wanted))
    if fields["files"] != "—":
        for path in fields["files"].replace("`", "").split(", "):
            if not re.match(r"^[\w./-]+\.\w+$", path) or os.path.isabs(path):
                return "not a file path: %r" % path
    for path in case.get("expect_files", []):
        if path not in fields["files"]:
            return "files lacks %s" % path
    return None


def grade(path, case, project):
    tools, answer, seen = read_run(path)
    if answer is None:
        return "none", "no answer"
    fields, options, problem = parse(answer)
    verdict = fields.get("verdict", "none")
    if problem:
        return verdict, problem
    if tools != ["Glob", "Grep", "Read"]:
        return verdict, "tools were %s" % tools
    if verdict != case["expect"]:
        return verdict, "wrong verdict"
    return verdict, (block_problem(fields, options, case["item"]["id"])
                     or cites_problem(answer, fields, case, project, seen))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--cases", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--project", required=True)
    args = ap.parse_args()

    total = good = 0
    print("%-4s %-34s %-4s %-15s %-15s %s" % ("ID", "CASE", "RUN", "EXPECT", "GOT", "RESULT"))
    for case in json.load(open(args.cases))["cases"]:
        for path in sorted(glob.glob(os.path.join(args.out, case["id"] + "-*.jsonl"))):
            got, problem = grade(path, case, args.project)
            total += 1
            good += problem is None
            run = re.search(r"-(\d+)\.jsonl$", path).group(1)
            print("%-4s %-34s %-4s %-15s %-15s %s" % (
                case["id"], case["name"], run, case["expect"], got, "PASS" if problem is None else "FAIL (%s)" % problem))
    print("\nmatched %d / %d" % (good, total))
    return 0 if total and good == total else 1


if __name__ == "__main__":
    sys.exit(main())
