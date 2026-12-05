#!/usr/bin/env bash
#
# Offline tests for /dtk:address-review: the rules SKILL.md must keep, the tools of its two
# agents, and the command that takes an approved reply out of the plan file.
#
#   bash skills/address-review/tests/run-tests.sh
#
# Nothing here calls claude or GitHub. Exit code is 0 only when every test passes.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/../../.." && pwd)"
SKILL="$ROOT/skills/address-review/SKILL.md"

[ -f "$SKILL" ] || { echo "FAIL  SKILL.md does not exist: $SKILL"; exit 1; }

TMP="$(mktemp -d -t dtk-address-review-tests.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
report() { # name ok detail
  if [ "$2" = 1 ]; then pass=$((pass + 1)); printf 'PASS  %s\n' "$1"
  else fail=$((fail + 1)); printf 'FAIL  %s\n        %s\n' "$1" "$3"; fi
}

SKILL_FLAT="$(tr '\n' ' ' < "$SKILL" | tr -s ' ')" # pins survive a reflow of the prose
pin() { # name text-that-must-stay
  if grep -qF -- "$2" <<<"$SKILL_FLAT"; then report "$1" 1 ""; else report "$1" 0 "SKILL.md no longer contains: $2"; fi
}

echo "== SKILL.md keeps the rules =="
pin "nothing before approval"               'Before the approval, change nothing: no edit, commit, push, reply or resolve'
pin "silence is not a yes"                  'Never treat silence as a yes'
pin "auto is explicit"                      'Never infer auto from the wording of the request'
pin "questions stay in the main session"    'Only the main session asks the user'
pin "resolve rule"                          'Resolve a thread only after its fix was pushed'
pin "disagreements stay open"               'A disagreement gets a reply and stays open'
pin "approved text is posted text"          'Post the reply exactly as approved'
pin "never force"                           'Never force-push'

report "SKILL.md never names a force flag" \
  "$(grep -qF -- '--force' "$SKILL" && echo 0 || echo 1)" "$(grep -nF -- '--force' "$SKILL")"

echo
echo "== the agents cannot write =="
for agent in comment-analyst plan-critic; do
  tools="$(awk '/^---[[:space:]]*$/{fm++; next} fm==1 && /^tools:/' "$ROOT/agents/$agent.md" 2>&1)"
  report "$agent has exactly Read, Grep and Glob" "$([ "$tools" = 'tools: Read, Grep, Glob' ] && echo 1 || echo 0)" "got '$tools'"
done

echo
echo "== scripts =="
missing=""
while IFS= read -r path; do [ -e "$ROOT/scripts/$path" ] || missing="$missing $path"; done \
  < <(grep -oE '\$SCRIPTS"?/[a-z-]+/[a-z-]+\.(sh|mjs|py)' "$SKILL" | sed -E 's#^\$SCRIPTS"?/##' | sort -u)
report "every script SKILL.md runs exists" "$([ -z "$missing" ] && echo 1 || echo 0)" "missing:$missing"
report "scripts are resolved with the shared idiom" \
  "$(grep -qxF "$(grep -m1 '^SCRIPTS=' "$ROOT/docs/conventions/script-resolution.md")" "$SKILL" && echo 1 || echo 0)" \
  "the SCRIPTS= line differs from docs/conventions/script-resolution.md"

echo
echo "== the reply that is posted is the one in the plan file =="
# The sed command SKILL.md gives, run as written on a plan with neighbouring blocks.
cat > "$TMP/plan.md" <<'PLAN'
<!-- reply:thread-10 -->
another one
<!-- /reply -->
<!-- reply:thread-101 -->
Good catch, `a && b` is "fixed".

Second paragraph, 100% of $HOME.
<!-- /reply -->
<!-- reply:review-201:1 -->
option one
<!-- /reply -->
<!-- reply:review-201:2 -->
option two
<!-- /reply -->
PLAN
cmd="$(grep -m1 "^sed -n '/^<!-- reply:" "$SKILL")"
taken() { # key
  local run="${cmd//<key>/$1}"
  run="${run//<plan>/$TMP/plan.md}"; run="${run//<scratch>/$TMP}"
  bash -c "$run" && cat "$TMP/reply-$1.md"
}
want='Good catch, `a && b` is "fixed".

Second paragraph, 100% of $HOME.'
got="$(taken thread-101 2>&1)"
report "a reply comes out whole and unchanged" "$([ -n "$cmd" ] && [ "$got" = "$want" ] && echo 1 || echo 0)" "got '$got' from '$cmd'"
got="$(taken review-201:2 2>&1)"
report "a decision posts the reply of the chosen option" "$([ "$got" = 'option two' ] && echo 1 || echo 0)" "got '$got'"

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
