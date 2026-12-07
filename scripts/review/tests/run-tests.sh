#!/usr/bin/env bash
#
# Offline tests for scripts/review/pr-threads.sh (collect, reply, resolve, rerequest).
#
#   bash scripts/review/tests/run-tests.sh
#
# `gh` is replaced by a stub kept in a temp dir, so nothing here reaches GitHub.
# Exit code is 0 only when every test passes.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$(cd "$HERE/.." && pwd)/pr-threads.sh"
FIX="$HERE/fixtures"

command -v jq >/dev/null || { echo "jq is required" >&2; exit 2; }

TMP="$(mktemp -d -t dtk-review-tests.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

pass=0; fail=0
report() { # name ok detail
  if [ "$2" = 1 ]; then pass=$((pass + 1)); printf 'PASS  %s\n' "$1"
  else fail=$((fail + 1)); printf 'FAIL  %s\n        %s\n' "$1" "$3"; fi
}

# Test-only gh. Every call appends one line to $STUB_LOG (newlines become spaces); a body sent
# with `--input -` is saved in $STUB_STDIN. Like the real gh, a GraphQL read returns only its
# first page unless the call has --paginate and the query follows $endCursor.
# STUB_FAIL names the call that fails: Threads, Reviews, Comments, diff or write.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/gh" <<'STUB'
#!/usr/bin/env bash
all="$*"
printf '%s\n' "${all//$'\n'/ }" >> "$STUB_LOG"
boom() { echo "gh: HTTP 502: stub failure" >&2; exit 1; }
pages() { # operation file
  [ "${STUB_FAIL:-}" = "$1" ] && boom
  case "$all" in
    *--paginate*'after:$endCursor'*) cat "$2" ;;
    *) jq -s '.[0]' "$2" ;;
  esac
  exit 0
}
case "$1 ${2:-}" in
  "repo view") echo '{"name":"shop","owner":{"id":"O_1","login":"acme"}}'; exit 0 ;;
  "pr view")   cat "$STUB_FIX/pr.json"; exit 0 ;;
  "pr diff")   [ "${STUB_FAIL:-}" = diff ] && boom
               printf 'diff --git a/src/a.mjs b/src/a.mjs\n+const x = 1;\n'; exit 0 ;;
  "api user")  echo '{"login":"ana","type":"User"}'; exit 0 ;;
  "api graphql")
    case "$all" in
      *"query Threads("*)  pages Threads  "$STUB_THREADS" ;;
      *"query Reviews("*)  pages Reviews  "$STUB_REVIEWS" ;;
      *"query Comments("*) pages Comments "$STUB_COMMENTS" ;;
      *resolveReviewThread*)
        [ "${STUB_FAIL:-}" = write ] && boom
        echo '{"data":{"resolveReviewThread":{"thread":{"id":"PRRT_x","isResolved":true}}}}'; exit 0 ;;
    esac ;;
esac
case "$all" in
  "api repos/acme/shop/collaborators/bo/permission")  echo '{"permission":"write"}'; exit 0 ;;
  "api repos/acme/shop/collaborators/dee/permission") echo '{"permission":"admin"}'; exit 0 ;;
  "api repos/acme/shop/collaborators/cy/permission")  echo '{"permission":"read"}'; exit 0 ;;
  # `ghost` is also a real account, so a lookup could answer; a deleted author must not inherit it.
  "api repos/acme/shop/collaborators/ghost/permission") echo '{"permission":"write"}'; exit 0 ;;
  "api repos/acme/shop/collaborators/"*)
    echo '{"message":"Not Found","status":"404"}'; echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  *"POST"*)
    [ "${STUB_FAIL:-}" = write ] && boom
    case "$all" in *"--input -"*) cat > "$STUB_STDIN" ;; esac
    echo '{"id":900,"html_url":"https://github.com/acme/shop/pull/7#new"}'; exit 0 ;;
esac
echo "stub gh: unexpected call: $all" >&2
exit 99
STUB
chmod +x "$TMP/bin/gh"
export PATH="$TMP/bin:$PATH" STUB_FIX="$FIX" STUB_LOG="$TMP/gh.log" STUB_STDIN="$TMP/stdin"

# run <args...>: sets OUT (stdout), ERR (stderr) and RC, with an empty gh log.
run() {
  : > "$STUB_LOG"; rm -f "$STUB_STDIN"
  if [ ! -f "$SCRIPT" ]; then OUT=""; ERR="pr-threads.sh does not exist"; RC=127; return; fi
  OUT="$(bash "$SCRIPT" "$@" 2>"$TMP/err")"; RC=$?
  ERR="$(cat "$TMP/err")"
}

# use <threads> <reviews> <comments>: the fixture files (paths) the next collect reads.
use() { export STUB_THREADS="$1" STUB_REVIEWS="$2" STUB_COMMENTS="$3"; }

# collect [args...]: runs `collect 7 --out <fresh dir> [args...]`; sets DIR and ITEMS.
n=0
collect() {
  n=$((n + 1)); DIR="$TMP/out-$n"; ITEMS="$DIR/items.json"
  run collect 7 --out "$DIR" "$@"
}

# holds <name> <jq expression>: the last collect exited 0 and the expression is true on its items.json.
holds() {
  local ok=1 why=""
  if [ "$RC" != 0 ]; then ok=0; why="exit $RC, wanted 0 (stderr: $ERR)"
  elif [ "$(jq "$2" "$ITEMS" 2>&1)" != true ]; then
    ok=0; why="not true: $2 in $(jq -c '[.verdicts, (.items[] | del(.comments, .url))]' "$ITEMS" 2>&1)"
  fi
  report "$1" "$ok" "$why"
}

# exits <name> <want-rc> <stderr-must-contain>: the last run ended that way.
exits() {
  local ok=1 why=""
  [ "$RC" = "$2" ] || { ok=0; why="exit $RC, wanted $2 (stderr: $ERR)"; }
  if [ "$ok" = 1 ] && ! grep -qF -- "$3" <<<"$ERR"; then ok=0; why="stderr '$ERR' does not contain '$3'"; fi
  report "$1" "$ok" "$why"
}

# called <name> <gh call must contain>...: the last run exited 0 and one gh call has every text.
called() {
  local name="$1" ok=1 why="" lines; shift
  lines="$(cat "$STUB_LOG")"
  local text; for text in "$@"; do lines="$(grep -F -- "$text" <<<"$lines")"; done
  [ -n "$lines" ] || { ok=0; why="no gh call with: $*; calls: $(cat "$STUB_LOG")"; }
  [ "$RC" = 0 ] || { ok=0; why="exit $RC, wanted 0 (stderr: $ERR)"; }
  report "$name" "$ok" "$why"
}

# silent <name>: the last run exited 2 and never called gh.
silent() {
  report "$1" "$([ "$RC" = 2 ] && [ ! -s "$STUB_LOG" ] && echo 1 || echo 0)" "exit $RC, wanted 2 with no gh call; calls: $(cat "$STUB_LOG") (stderr: $ERR)"
}

NO_THREADS="$FIX/threads-empty.json"; NO_REVIEWS="$FIX/reviews-empty.json"; NO_COMMENTS="$FIX/comments-empty.json"

echo "== collect: the file =="
use "$FIX/threads.json" "$FIX/reviews.json" "$FIX/comments.json"
collect
report "collect prints the path of items.json" "$([ "$RC" = 0 ] && [ "$OUT" = "$ITEMS" ] && echo 1 || echo 0)" "exit $RC, stdout '$OUT', wanted '$ITEMS' (stderr: $ERR)"
report "collect saves the diff next to it" "$(grep -qF 'diff --git a/src/a.mjs' "$DIR/pr.diff" 2>/dev/null && echo 1 || echo 0)" "no usable $DIR/pr.diff (stderr: $ERR)"
holds "the PR fields match the interface" 'del(.items, .verdicts) == {
  repo: "acme/shop", pr: 7, me: "ana", author: "ana", authored_by_me: true,
  head_ref: "feature/export", head_sha: "0123456789abcdef0123456789abcdef01234567", base_ref: "main", state: "OPEN"}'
holds "a thread item matches the interface" '(.items[] | select(.id == "thread-101")) == {
  id: "thread-101", kind: "thread", owes: "yes", author: "bo", author_type: "User", trusted: true, tag: "CR",
  path: "src/a.mjs", line: 42, outdated: false, thread_id: "PRRT_101",
  url: "https://github.com/acme/shop/pull/7#discussion_r101",
  comments: [{author: "bo", body: "**CR:** fix this", created_at: "2026-12-01T10:00:00Z"}]}'
holds "a comment item has the same fields, null outside threads" '(.items[] | select(.id == "comment-301")) == {
  id: "comment-301", kind: "comment", owes: "yes", author: "bo", author_type: "User", trusted: true, tag: "none",
  path: null, line: null, outdated: false, thread_id: null,
  url: "https://github.com/acme/shop/pull/7#issuecomment-301",
  comments: [{author: "bo", body: "Can this also export XLSX?", created_at: "2026-12-01T10:00:00Z"}]}'

echo
echo "== collect: threads on code lines =="
holds "a thread whose last comment is the reviewer's owes a response" '[.items[] | select(.id == "thread-101") | .owes] == ["yes"]'
holds "a thread whose last comment is mine is absent" 'any(.items[]; .id == "thread-102") | not'
holds "a resolved thread is absent" 'any(.items[]; .id == "thread-103") | not'
holds "an outdated thread falls back to its original line" '[.items[] | select(.id == "thread-104") | [.outdated, .line]] == [[true, 17]]'
holds "a Bot comment on a code line is kept and trusted" '[.items[] | select(.id == "thread-105") | [.author_type, .trusted]] == [["Bot", true]]'
holds "a thread I opened belongs to the person who replied" '[.items[] | select(.id == "thread-109") | [.author, .tag, .trusted]] == [["dee", "CR", true]]'
holds "my unsent draft reply does not answer a thread" '[.items[] | select(.id == "thread-110") | [.owes, (.comments | length)]] == [["yes", 1]]'

# 101 threads: 100 on the first page, 1 on the second.
jq -c '.data.repository.pullRequest.reviewThreads.nodes[0] as $t
  | def page($from; $to; $next): .data.repository.pullRequest.reviewThreads |=
      {pageInfo: {hasNextPage: ($next != null), endCursor: $next},
       nodes: [range($from; $to) as $i | $t | .id = "PRRT_\($i)"
               | .opening.nodes[0].fullDatabaseId = "\($i)" | .comments.nodes[0].fullDatabaseId = "\($i)"]};
  page(1000; 1100; "CURSOR_1"), page(1100; 1101; null)' "$FIX/threads.json" > "$TMP/threads-101.json"
use "$TMP/threads-101.json" "$NO_REVIEWS" "$NO_COMMENTS"
collect
holds "101 threads over two pages give 101 items" '[.items[].id] | unique | length == 101'

# A thread of 102 comments: GitHub returns the opening one apart from the newest 100.
long_thread() { # login of the newest comment
  jq --arg last "$1" '.data.repository.pullRequest.reviewThreads.nodes |= [.[0]
    | .comments.nodes[0] as $c
    | .comments.nodes = [range(2; 102) as $i | $c | .fullDatabaseId = "\(5000 + $i)" | .body = "reply \($i)"
                         | .author.login = (if $i == 101 then $last elif $last == "bo" then "ana" else "bo" end)]]' "$FIX/threads.json"
}
long_thread bo > "$TMP/long-bo.json"; long_thread ana > "$TMP/long-ana.json"
use "$TMP/long-bo.json" "$NO_REVIEWS" "$NO_COMMENTS"
collect
holds "a thread with more than 100 comments: the newest decides, the id is the first's" '[.items[] | [.id, .owes]] == [["thread-101", "yes"]]'
holds "a thread with more than 100 comments keeps its opening comment and tag" '.items[0] | [.tag, .comments[0].body, .comments[-1].body, (.comments | length)] == ["CR", "**CR:** fix this", "reply 101", 101]'
use "$TMP/long-ana.json" "$NO_REVIEWS" "$NO_COMMENTS"
collect
holds "a thread with more than 100 comments whose newest is mine is absent" '.items == []'

echo
echo "== collect: review summaries and general comments =="
use "$FIX/threads.json" "$FIX/reviews.json" "$FIX/comments.json"
collect
holds "a review summary with text owes a response" '[.items[] | select(.id == "review-201") | [.kind, .owes]] == [["review", "yes"]]'
holds "a review summary with an empty body is absent" 'any(.items[]; .id == "review-202") | not'
holds "a PENDING review is absent" 'any(.items[]; .id == "review-203") | not'
holds "a general comment owes a response" '[.items[] | select(.id == "comment-301") | [.kind, .owes]] == [["comment", "yes"]]'
holds "a review summary by a Bot is absent" 'any(.items[]; .id == "review-204") | not'
holds "a general comment by a Bot is absent" 'any(.items[]; .id == "comment-302") | not'
holds "my own summaries and comments are absent" 'any(.items[]; .id == "review-206" or .id == "comment-300") | not'
holds "verdicts hold each reviewer's latest verdict; a later comment does not replace it" '.verdicts == {"bo": "CHANGES_REQUESTED", "cy": "APPROVED"}'

use "$NO_THREADS" "$FIX/reviews.json" "$FIX/comments-answered.json"
collect
holds "a comment answered with my marker is absent" 'any(.items[]; .id == "comment-301") | not'
holds "a marked reply answers only the comment it names" '[.items[] | select(.id == "comment-304" or .id == "review-201") | .owes] == ["yes", "yes"]'
use "$NO_THREADS" "$FIX/reviews.json" "$FIX/comments-review-answered.json"
collect
holds "a review summary answered with my marker is absent" '[.items[].id] == ["comment-301"]'
use "$NO_THREADS" "$FIX/reviews.json" "$FIX/comments-forged-marker.json"
collect
holds "a marker written by someone else is ignored" '[.items[] | select(.id == "comment-301") | .owes] == ["yes"]'
use "$NO_THREADS" "$FIX/reviews.json" "$FIX/comments-unmarked-reply.json"
collect
holds "my later comment without a marker makes it maybe-answered" '[.items[] | select(.id == "comment-301" or .id == "review-201") | .owes] == ["maybe-answered", "maybe-answered"]'
holds "my earlier comment without a marker changes nothing" '[.items[] | select(.id == "comment-304") | .owes] == ["yes"]'

echo
echo "== collect: who is trusted =="
use "$FIX/threads.json" "$FIX/reviews.json" "$FIX/comments.json"
collect
holds "a reviewer with read permission is not trusted" '[.items[] | select(.id == "thread-106") | .trusted] == [false]'
holds "a read user replying in a trusted reviewer's thread makes it untrusted" '[.items[] | select(.id == "thread-107") | [.author, .trusted]] == [["bo", false]]'
holds "a deleted account is ghost and not trusted" '[.items[] | select(.id == "thread-108") | [.author, .trusted]] == [["ghost", false]]'
asked="$(grep -c 'collaborators/bo/permission' "$STUB_LOG")"
report "permission is asked once per person" "$([ "$asked" = 1 ] && echo 1 || echo 0)" "asked $asked times for bo (stderr: $ERR)"

echo
echo "== collect: tags and filters =="
holds "'**CR:** fix this' is tagged CR" '[.items[] | select(.id == "thread-101") | .tag] == ["CR"]'
holds "'Crash here' has no tag" '[.items[] | select(.id == "thread-104") | .tag] == ["none"]'
holds "'Q&A page leaks.' has no tag" '[.items[] | select(.id == "thread-108") | .tag] == ["none"]'
holds "'FFT: …' and 'Q: …' are tagged" '[.items[] | select(.id == "thread-106" or .id == "thread-107") | .tag] == ["FFT", "Q"]'
collect --reviewer bo
holds "--reviewer keeps only that person's items" '([.items[].author] | unique) == ["bo"] and (.items | length) == 6'
holds "--reviewer leaves verdicts whole" '.verdicts == {"bo": "CHANGES_REQUESTED", "cy": "APPROVED"}'
collect --reviewer BO
holds "--reviewer ignores case, as GitHub logins do" '.items | length == 6'

echo
echo "== collect: the PR reference and failures =="
n=$((n + 1)); DIR="$TMP/out-$n"; ITEMS="$DIR/items.json"; run collect --out "$DIR"
holds "no reference means the current branch's PR" '[.repo, .pr] == ["acme/shop", 7]'
for op in Threads Reviews Comments diff; do
  export STUB_FAIL="$op"; collect; unset STUB_FAIL
  report "a gh failure ($op) exits 1 and writes nothing" \
    "$([ "$RC" = 1 ] && [ -z "$(ls -A "$DIR" 2>/dev/null)" ] && echo 1 || echo 0)" "exit $RC, wanted 1; $DIR holds: $(ls -A "$DIR" 2>/dev/null) (stderr: $ERR)"
done
run collect 7;                          silent "collect without --out exits 2"
run collect 7 --out;                    silent "--out without a value exits 2"
run collect 7 --out "$TMP/x" --bogus;   silent "an unknown option exits 2"
run collect hello --out "$TMP/x";       exits  "text that is not a PR reference exits 2" 2 "not a pull request reference"
run frobnicate;                         exits  "an unknown command exits 2" 2 "usage"
run;                                    exits  "no command exits 2" 2 "usage"

echo
echo "== reply =="
printf 'Fixed in `a1b2c3d`.\n\n"Quoted" $HOME & 100%%\n' > "$TMP/body.md"
# sent_body <name> <jq expression>: the last run exited 0 and the expression is true on the JSON it posted;
# $want is the text of body.md.
sent_body() {
  local got; got="$(jq --rawfile want "$TMP/body.md" "$2" "$STUB_STDIN" 2>&1)"
  report "$1" "$([ "$RC" = 0 ] && [ "$got" = true ] && echo 1 || echo 0)" "exit $RC, posted: $(cat "$STUB_STDIN" 2>/dev/null) (stderr: $ERR)"
}
run reply 7 --repo acme/shop --item thread-101 --body-file "$TMP/body.md"
called "a thread reply goes to that comment's replies" "POST" "repos/acme/shop/pulls/7/comments/101/replies"
sent_body "a thread reply posts the body unchanged" '. == {body: $want}'
run reply 7 --repo acme/shop --item comment-301 --body-file "$TMP/body.md"
called "a reply to a general comment is a new general comment" "POST" "repos/acme/shop/issues/7/comments"
sent_body "a general reply keeps the body and ends with the marker" '(.body | startswith($want)) and (.body | endswith("\n\n<!-- dtk:address-review re:comment-301 -->"))'
run reply 7 --repo acme/shop --item review-201 --body-file "$TMP/body.md"
called "a reply to a review summary is a new general comment" "POST" "repos/acme/shop/issues/7/comments"
sent_body "a review reply ends with the marker for that review" '.body | endswith("<!-- dtk:address-review re:review-201 -->")'
run reply 7 --repo acme/shop --item thread-101 < "$TMP/body.md"
sent_body "without --body-file the body comes from stdin" '. == {body: $want}'
run reply 7 --repo acme/shop --item thread-101 < /dev/null;        silent "a reply with an empty body exits 2 and calls nothing"
printf ' \n\n' > "$TMP/blank"
run reply 7 --repo acme/shop --item comment-301 --body-file "$TMP/blank"; silent "a reply with only blank lines exits 2 and calls nothing"
run reply 7 --repo acme/shop --item comment-301 --body-file "$TMP/none";  silent "a missing body file exits 2"
run reply 7 --repo acme/shop --item 301 --body-file "$TMP/body.md";       silent "an item id of an unknown kind exits 2"
run reply 7 --item thread-101 --body-file "$TMP/body.md";                 silent "a reply without --repo exits 2"
export STUB_FAIL=write; run reply 7 --repo acme/shop --item thread-101 --body-file "$TMP/body.md"; unset STUB_FAIL
exits "a reply GitHub refuses exits 1" 1 "502"

echo
echo "== resolve and rerequest =="
run resolve PRRT_x
called "resolve sends that thread id to resolveReviewThread" "resolveReviewThread" "id=PRRT_x"
run resolve;                            silent "resolve without a thread id exits 2"
export STUB_FAIL=write; run resolve PRRT_x; unset STUB_FAIL
exits "a resolve GitHub refuses exits 1" 1 "502"
run rerequest 7 --repo acme/shop bo
called "rerequest asks that reviewer again" "POST" "repos/acme/shop/pulls/7/requested_reviewers" "reviewers[]=bo"
run rerequest 7 --repo acme/shop;       silent "rerequest without a login exits 2"

echo
printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" = 0 ]
