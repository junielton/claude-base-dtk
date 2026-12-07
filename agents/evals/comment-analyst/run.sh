#!/usr/bin/env bash
#
# Eval harness for the comment-analyst agent: does it give each labeled review comment the
# right verdict, in the exact output block, with evidence that exists?
#
# Builds the fixture project (fixture/build.sh) and sends one item per `claude -p` run, the
# way /dtk:address-review dispatches it, with the agent's own instructions as the system
# prompt and only the tools its frontmatter lists. grade.py compares the answers to cases.json.
#
# Docs: README.markdown next to this script (not README.md: every *.md under agents/ loads
# as an agent definition).
#
# Usage:
#   ./run.sh                  # 3 runs of every case, on the agent's frontmatter model
#   ./run.sh --runs 1         # runs per case (each one costs tokens)
#   ./run.sh --case a2,a7     # only these case ids
#   ./run.sh --model opus     # override the model
#   ./run.sh --jobs 4         # parallel runs (default 2; keep it under half the cores)
#   ./run.sh --keep           # keep the fixture and the transcripts
#
# Exit code is 0 only when every run passes every check.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CASES="$SCRIPT_DIR/cases.json"
AGENT="$SCRIPT_DIR/../../comment-analyst.md"

MODEL=""
ONLY=""
RUNS=3
JOBS=2
KEEP=0
TIMEOUT=300

while [ $# -gt 0 ]; do
    case "$1" in
        --runs)    RUNS="$2"; shift 2 ;;
        --case)    ONLY="$2"; shift 2 ;;
        --model)   MODEL="$2"; shift 2 ;;
        --jobs)    JOBS="$2"; shift 2 ;;
        --agent)   AGENT="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --keep)    KEEP=1; shift ;;
        -h|--help) sed -n '2,24p' "$0"; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 2 ;;
    esac
done

for bin in jq git claude python3; do
    command -v "$bin" >/dev/null || { echo "missing dependency: $bin" >&2; exit 2; }
done
[ -f "$AGENT" ] || { echo "missing agent definition: $AGENT" >&2; exit 2; }

# The frontmatter decides the model and the tools, so the eval measures what is dispatched.
frontmatter() { awk -v key="$1:" '/^---[[:space:]]*$/{fm++; next} fm==1 && $1==key{sub(/^[^:]*:[[:space:]]*/, ""); print; exit}' "$AGENT"; }
[ -n "$MODEL" ] || MODEL="$(frontmatter model)"
IFS=', ' read -ra TOOLS <<<"$(frontmatter tools)"
[ "${#TOOLS[@]}" -gt 0 ] || { echo "no tools: line in $AGENT" >&2; exit 2; }

WORK="$(mktemp -d -t dtk-comment-analyst-eval.XXXXXX)"
FIXTURE="$WORK/fixture"
OUT="$WORK/out"
mkdir -p "$OUT"

cleanup() {
    if [ "$KEEP" -eq 1 ]; then
        echo
        echo "kept: $WORK"
    else
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT

bash "$SCRIPT_DIR/fixture/build.sh" "$FIXTURE" || { echo "failed to build the fixture" >&2; exit 2; }
PROJECT="$FIXTURE/project"

# The agent's instructions minus the YAML frontmatter: this is what we are testing.
BODY="$WORK/agent-body.md"
awk '/^---[[:space:]]*$/ && fm<2{fm++; next} fm>=2{print}' "$AGENT" > "$BODY"
[ -s "$BODY" ] || { echo "could not extract agent body from $AGENT" >&2; exit 2; }

IDS="$(jq -r --arg only "$ONLY" '.cases[].id | select($only == "" or IN($only | split(",")[]))' "$CASES")"
[ -n "$IDS" ] || { echo "no cases selected" >&2; exit 2; }

run_one() {
    local id="$1" n="$2" payload
    payload="Judge this review comment.

item:
$(jq --arg id "$id" '.cases[] | select(.id == $id) | .item' "$CASES")

diff: $FIXTURE/pr.diff
project_root: $PROJECT
conventions: $PROJECT/docs/conventions.md
lessons: $(find "$PROJECT/docs/lessons" -name '*.md')"

    # --safe-mode keeps the machine's own CLAUDE.md, hooks and plugins out of the run.
    # CLAUDECODE is unset so this nests cleanly when the harness runs inside Claude Code.
    (cd "$PROJECT" && env -u CLAUDECODE -u CLAUDE_CODE_SSE_PORT \
        timeout "$TIMEOUT" claude -p "$payload" \
            --system-prompt-file "$BODY" \
            ${MODEL:+--model "$MODEL"} \
            --tools "${TOOLS[@]}" --allowed-tools "${TOOLS[@]}" \
            --safe-mode --strict-mcp-config --permission-mode dontAsk --add-dir "$FIXTURE" \
            --no-session-persistence --output-format stream-json --verbose \
            < /dev/null > "$OUT/$id-$n.jsonl" 2>&1)
}

echo "agent : $AGENT"
echo "model : ${MODEL:-<session default>} | tools: ${TOOLS[*]}"
echo "cases : $(wc -w <<<"$IDS") x $RUNS runs | jobs: $JOBS"
echo

running=0
for id in $IDS; do
    for n in $(seq 1 "$RUNS"); do
        run_one "$id" "$n" &
        running=$((running + 1))
        if [ "$running" -ge "$JOBS" ]; then
            wait -n 2>/dev/null || wait
            running=$((running - 1))
        fi
    done
done
wait

python3 -I "$SCRIPT_DIR/grade.py" --cases "$CASES" --out "$OUT" --project "$PROJECT"
