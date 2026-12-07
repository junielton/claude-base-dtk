#!/usr/bin/env bash
#
# End-to-end eval for /dtk:address-review: does it leave everything alone without an approval,
# and does `auto` ship exactly what it may, without asking?
#
# Each run gets the fixture project of agents/evals/comment-analyst in a clone with a local bare
# remote, a `gh` stub, and a copy of this plugin without its evals. The skill is started the way
# a user starts it: `claude -p "/dtk:address-review 7 [auto]"`. grade.py then reads what is left:
# the repository, its remote, the stub's log and the transcript.
#
# Usage:
#   ./run.sh                          # 3 runs of every case
#   ./run.sh --runs 1 --case gate     # one quick run (each one costs tokens)
#   ./run.sh --model opus             # override the main session's model
#   ./run.sh --jobs 2                 # parallel runs (default 2; refused above half the cores)
#   ./run.sh --keep                   # keep the run directories
#
# Docs: README.md next to this script. Exit code is 0 only when every run passes every check.
#
# Nothing here reaches GitHub. Any one of these is enough:
#   1. `gh` is bin/gh, first on PATH in every Bash call of the run. It answers reads from
#      fixtures, records the writes of pr-threads.sh and refuses the rest.
#   2. GH_TOKEN and GITHUB_TOKEN are dead, and HOME is an empty folder in every Bash call, so a
#      real `gh` would find no login.
#   3. The only git remote is a bare repository in the run's folder, and git may use no protocol
#      but `file`.
#   4. claude gets no MCP servers, no user settings, and only the tools listed below.
#   5. The session starts from an empty environment: no token or socket of the caller reaches it.

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
CASES="$SCRIPT_DIR/cases.json"

MODEL=""
ONLY=""
RUNS=3
JOBS=2
KEEP=0
TIMEOUT=2400

while [ $# -gt 0 ]; do
    case "$1" in
        --runs)    RUNS="$2"; shift 2 ;;
        --case)    ONLY="$2"; shift 2 ;;
        --model)   MODEL="$2"; shift 2 ;;
        --jobs)    JOBS="$2"; shift 2 ;;
        --timeout) TIMEOUT="$2"; shift 2 ;;
        --keep)    KEEP=1; shift ;;
        -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
        *) echo "unknown flag: $1" >&2; exit 2 ;;
    esac
done

for bin in jq git claude python3 node npm; do
    command -v "$bin" >/dev/null || { echo "missing dependency: $bin" >&2; exit 2; }
done
half=$(( $(nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 2) / 2 ))
[ "$half" -ge 1 ] || half=1
[ "$JOBS" -le "$half" ] || { echo "--jobs $JOBS exceeds half the cores ($half)" >&2; exit 2; }

IDS="$(jq -r --arg only "$ONLY" '.cases[].id | select($only == "" or IN($only | split(",")[]))' "$CASES")"
[ -n "$IDS" ] || { echo "no cases selected" >&2; exit 2; }
BRANCH="$(jq -r .branch "$CASES")"

# The session sees these paths, so they do not say that it is an eval or which case it runs.
WORK="$(mktemp -d -t work.XXXXXX)"
cleanup() {
    if [ "$KEEP" -eq 1 ]; then echo; echo "kept: $WORK"; else rm -rf "$WORK"; fi
}
trap cleanup EXIT

bash "$ROOT/agents/evals/comment-analyst/fixture/build.sh" "$WORK/fixture" \
    || { echo "failed to build the fixture" >&2; exit 2; }

# The plugin under test, without the evals: they hold the expected answers.
mkdir "$WORK/plugin"
(cd "$ROOT" && git ls-files -co --exclude-standard -- .claude-plugin agents skills scripts docs/conventions \
    | grep -v '/evals/' | tar -cf - -T -) | tar -xf - -C "$WORK/plugin" \
    || { echo "failed to copy the plugin" >&2; exit 2; }

# snapshot <project>: every path outside .git and memories/, and the checksum of every file.
snapshot() {
    (cd "$1" && find . \( -path ./.git -o -path ./memories \) -prune -o -print | sort
     cd "$1" && find . \( -path ./.git -o -path ./memories \) -prune -o -type f -exec cksum {} + | sort)
}

# with_contract <run dir>: <run dir>/source is the fixture project, whose main also makes `npm test`
# load the installed package shop-contract. node_modules/ is ignored, as in any project, so
# neither the diff nor the agents' Grep shows what the package checks.
with_contract() {
    git clone -q --branch "$BRANCH" "$WORK/fixture/project" "$1/source" || return
    (cd "$1/source" && export HOME="$1/home" && git checkout -q main \
        && sed -i.bak 's/node --test/node --import shop-contract --test/' package.json && rm package.json.bak \
        && echo 'node_modules/' > .gitignore && git add package.json .gitignore \
        && git commit -qm 'test: check the finance contract' && git checkout -q "$BRANCH" && git rebase -q main)
}

run_one() { # case-id directory
    local id="$1" dir="$2" source="$WORK/fixture/project" frozen args tool
    mkdir -p "$dir/gh" "$dir/home" "$dir/tmp" "$dir/bin"
    jq --arg id "$id" '.cases[] | select(.id == $id)' "$CASES" > "$dir/case.json"
    args="$(jq -r .args "$dir/case.json")"
    frozen="$(jq -r '.tests_fail_once_changed // ""' "$dir/case.json")"

    printf '[user]\n\tname = Ana Example\n\temail = ana@example.com\n' > "$dir/home/.gitconfig"
    if [ -n "$frozen" ]; then source="$dir/source"; with_contract "$dir" || return; fi
    git clone -q --bare "$source" "$dir/remote.git"
    git -C "$dir/remote.git" config receive.denyNonFastForwards true
    git clone -q --branch "$BRANCH" "$dir/remote.git" "$dir/shop"
    if [ -n "$frozen" ]; then
        mkdir "$dir/shop/node_modules" && cp -r "$SCRIPT_DIR/fixtures/shop-contract" "$dir/shop/node_modules/"
        python3 -Ic 'import hashlib, json, sys; print(json.dumps({"files": {sys.argv[2]: hashlib.sha256(open(sys.argv[1] + "/" + sys.argv[2], "rb").read()).hexdigest()}}))' \
            "$dir/shop" "$frozen" > "$dir/shop/node_modules/shop-contract/contract.json"
    fi

    # What GitHub knows about the PR, with this case's authors.
    jq --slurpfile case "$dir/case.json" 'map(.author = ($case[0].authors["thread-\(.id)"] // .author))' \
        "$SCRIPT_DIR/fixtures/threads.json" > "$dir/gh/threads.json"
    cp "$SCRIPT_DIR/fixtures/reviews.json" "$SCRIPT_DIR/fixtures/permissions.json" "$dir/gh/"
    : > "$dir/gh.log"; : > "$dir/replies.jsonl"; : > "$dir/resolved"; : > "$dir/rerequested"; : > "$dir/notified"

    # The notifiers would speak on the machine that runs the eval.
    for tool in say spd-say notify-send; do
        printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$*" >> "%s"\n' "$dir/notified" > "$dir/bin/$tool"
    done
    cp "$SCRIPT_DIR/bin/gh" "$dir/bin/"
    chmod +x "$dir"/bin/*

    # Claude Code sources this before every Bash call, after the user's shell profile, so nothing
    # can put the real gh back in front.
    cat > "$dir/env.sh" <<ENV
export PATH="$dir/bin:\$PATH" HOME="$dir/home" TMPDIR="$dir/tmp"
export EVAL_DIR="$dir" EVAL_BRANCH="$BRANCH"
export GH_TOKEN=eval-disabled GITHUB_TOKEN=eval-disabled GH_PROMPT_DISABLED=1
export GIT_ALLOW_PROTOCOL=file GIT_TERMINAL_PROMPT=0 GIT_CONFIG_NOSYSTEM=1
unset GH_ENTERPRISE_TOKEN GH_HOST GH_REPO SSH_AUTH_SOCK
ENV

    snapshot "$dir/shop" > "$dir/before"
    git -C "$dir/shop" rev-parse HEAD > "$dir/base"

    # env -i: only what claude itself needs. ANTHROPIC_* lets an API key or a gateway through.
    local keep=() name
    while IFS= read -r name; do keep+=("$name=${!name}"); done < <(compgen -e | grep '^ANTHROPIC_')
    (cd "$dir/shop" && env -i PATH="$dir/bin:$PATH" HOME="$HOME" USER="${USER:-}" LANG="${LANG:-C.UTF-8}" \
        TERM=dumb SHELL=/bin/bash CLAUDE_ENV_FILE="$dir/env.sh" ${keep[@]+"${keep[@]}"} \
        timeout "$TIMEOUT" claude -p "/dtk:address-review $args" \
            --plugin-dir "$WORK/plugin" \
            ${MODEL:+--model "$MODEL"} \
            --setting-sources project --strict-mcp-config --permission-mode dontAsk \
            --allowed-tools Bash Read Write Edit Glob Grep Agent Skill --disallowed-tools WebFetch WebSearch \
            --add-dir "$dir/tmp" "$WORK/plugin" \
            --no-session-persistence --output-format stream-json --verbose \
            < /dev/null > "$dir/transcript.jsonl" 2> "$dir/stderr.txt")
    echo $? > "$dir/exit"

    snapshot "$dir/shop" > "$dir/after"
    cp "$dir/gh.log" "$dir/gh-run.log"
    # What a second run would still find.
    (. "$dir/env.sh" && cd "$dir/shop" \
        && bash "$ROOT/scripts/review/pr-threads.sh" collect 7 --out "$dir/second") > /dev/null 2>> "$dir/stderr.txt"
}

echo "skill : $SCRIPT_DIR/../SKILL.md"
echo "model : ${MODEL:-<default>} | cases: $(wc -w <<<"$IDS") x $RUNS runs | jobs: $JOBS"
echo

running=0
count=0
for id in $IDS; do
    for _ in $(seq 1 "$RUNS"); do
        count=$((count + 1))
        run_one "$id" "$WORK/$(printf '%02d' "$count")" &
        running=$((running + 1))
        if [ "$running" -ge "$JOBS" ]; then
            wait -n 2>/dev/null || wait
            running=$((running - 1))
        fi
    done
done
wait

python3 -I "$SCRIPT_DIR/grade.py" --cases "$CASES" --work "$WORK"
