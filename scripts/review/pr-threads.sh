#!/usr/bin/env bash
#
# The GitHub side of /dtk:address-review for one pull request: collect the feedback that still
# owes a response, reply to it, resolve a thread, ask a reviewer to look again.
#
#   pr-threads.sh collect [<pr-ref>] --out <dir> [--reviewer <login>]
#   pr-threads.sh reply <pr> --repo <owner/repo> --item <item-id> [--body-file <f>]   # else stdin
#   pr-threads.sh resolve <thread_id>
#   pr-threads.sh rerequest <pr> --repo <owner/repo> <login>
#
# collect is read-only. <pr-ref> is anything story-target.sh accepts; without it, the current
# branch's PR. It writes <dir>/pr.diff and <dir>/items.json and prints the path of items.json.
# `items` holds only what owes a response:
#   thread   unresolved, and its last comment is not the user's
#   review   a review summary with text, not by a bot, without a reply carrying its marker
#   comment  a general PR comment, under the same rule as a summary
# Summaries and general comments have no thread, so `reply` adds the hidden marker
# <!-- dtk:address-review re:<item-id> --> and collect looks for it in the user's own comments.
# A later general comment by the user without a marker makes an item `maybe-answered`.
#
# reply prints the URL of the new comment.
#
# Exit: 0 done, 1 a gh call failed (collect then writes nothing), 2 bad usage.
# Needs bash, jq and an authenticated gh.

set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fail() { echo "pr-threads: $*" >&2; exit 1; }
usage() {
  [ $# -gt 0 ] && echo "pr-threads: $*" >&2
  sed -n 's/^#   \(pr-threads\.sh .*\)/usage: \1/p' "${BASH_SOURCE[0]}" >&2
  exit 2
}

is_number() { [[ "$1" =~ ^[0-9]+$ ]]; }
is_repo() { [[ "$1" =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ ]]; }

# graphql_pages <owner> <repo> <pr> <query>: prints every page, one JSON document each.
# gh --paginate follows one cursor per query, which is why collect runs three queries.
graphql_pages() {
  gh api graphql --paginate -f owner="$1" -f name="$2" -F pr="$3" -f query="$4"
}

THREADS_QUERY='query Threads($owner:String!,$name:String!,$pr:Int!,$endCursor:String){
  repository(owner:$owner,name:$name){ pullRequest(number:$pr){
    reviewThreads(first:50,after:$endCursor){
      pageInfo{ hasNextPage endCursor }
      nodes{
        id isResolved isOutdated path line originalLine
        opening: comments(first:1){ nodes{ ...C } }
        comments(last:100){ nodes{ ...C } }
      } } } } }
  fragment C on PullRequestReviewComment{
    fullDatabaseId author{ __typename login } body createdAt state url }'

REVIEWS_QUERY='query Reviews($owner:String!,$name:String!,$pr:Int!,$endCursor:String){
  repository(owner:$owner,name:$name){ pullRequest(number:$pr){
    reviews(first:100,after:$endCursor){
      pageInfo{ hasNextPage endCursor }
      nodes{ fullDatabaseId author{ __typename login } state body submittedAt url }
    } } } }'

COMMENTS_QUERY='query Comments($owner:String!,$name:String!,$pr:Int!,$endCursor:String){
  repository(owner:$owner,name:$name){ pullRequest(number:$pr){
    comments(first:100,after:$endCursor){
      pageInfo{ hasNextPage endCursor }
      nodes{ fullDatabaseId author{ __typename login } body createdAt url }
    } } } }'

# Builds items.json without `trusted`, which needs one more call per person.
ITEMS_JQ='
  def login: .author.login // "ghost";
  def type: .author.__typename // "User";
  def tag: (capture("^\\W*(?<t>CR|FFT|Q)[\\s*_`]*:"; "i").t | ascii_upcase) // "none";
  def nodes(f): [.[].data.repository.pullRequest | f | .nodes[]];
  def shown: {author: login, body, created_at: (.createdAt // .submittedAt)};

  ($me[0].login) as $me
  | ($pr[0]) as $pr
  | ($comments | nodes(.comments)) as $general
  | ($reviews | nodes(.reviews) | map(select(.state != "PENDING"))) as $submitted

  # What the user already said outside threads: marked answers, and the rest.
  | [$general[] | select(login == $me)
     | {at: .createdAt, re: [.body | scan("<!-- dtk:address-review re:([a-z]+-[0-9]+) -->")[0]]}] as $mine
  | [$mine[].re[]] as $answered
  | [$mine[] | select(.re == []) | .at] as $unmarked

  # One item for a review summary or a general comment; nothing when it owes no response.
  | def standalone($kind):
      "\($kind)-\(.fullDatabaseId)" as $id
      | shown as $c
      | select($c.author != $me and type != "Bot" and ($c.body | test("\\S")))
      | select(any($answered[]; . == $id) | not)
      | {id: $id, kind: $kind,
         owes: (if any($unmarked[]; . > $c.created_at) then "maybe-answered" else "yes" end),
         author: $c.author, author_type: type, trusted: false, tag: ($c.body | tag),
         path: null, line: null, outdated: false, thread_id: null, url, comments: [$c]};

  {
    repo: $repo, pr: $pr.number, me: $me,
    author: (($pr.author.login // "") | if . == "" then "ghost" else . end),
    authored_by_me: ($pr.author.login == $me),
    head_ref: $pr.headRefName, head_sha: $pr.headRefOid, base_ref: $pr.baseRefName, state: $pr.state,
    verdicts: ([$submitted[] | select(login != $me)
                | select(.state == "APPROVED" or .state == "CHANGES_REQUESTED" or .state == "DISMISSED")]
               | sort_by(.submittedAt) | map({key: login, value: .state}) | from_entries),
    items: (
      [ ($threads | nodes(.reviewThreads))[]
        | select(.isResolved | not)
        | .opening.nodes[0] as $first
        # The newest 100 comments, plus the opening one when it is older. Unsent drafts do not count.
        | (.comments.nodes as $last
           | if any($last[]; .fullDatabaseId == $first.fullDatabaseId) then $last else [$first] + $last end
           | map(select(.state != "PENDING"))) as $all
        | select(($all | length) > 0 and ($all[-1] | login) != $me)
        # The feedback is the first comment by someone else, also in a thread the user opened.
        | ([$all[] | select(login != $me)][0]) as $ask
        | {id: "thread-\($first.fullDatabaseId)", kind: "thread", owes: "yes",
           author: ($ask | login), author_type: ($ask | type), trusted: false, tag: ($ask.body | tag),
           path, line: (.line // .originalLine), outdated: .isOutdated,
           thread_id: .id, url: $first.url, comments: [$all[] | shown],
           people: [$all[] | select(login != $me) | {login: login, type: type}]} ]
      + [ $submitted[] | standalone("review") + {people: [{login: login, type: type}]} ]
      + [ $general[] | standalone("comment") + {people: [{login: login, type: type}]} ]
      | map(select($reviewer == "" or (.author | ascii_downcase) == ($reviewer | ascii_downcase)))
    )
  }'

cmd_collect() {
  local ref="" out="" reviewer=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --out)      [ -n "${2:-}" ] || usage "--out needs a directory"; out="$2"; shift 2 ;;
      --reviewer) [ -n "${2:-}" ] || usage "--reviewer needs a login"; reviewer="$2"; shift 2 ;;
      -*)         usage "unknown option: $1" ;;
      *)          [ -z "$ref" ] || usage "unexpected argument: $1"; ref="$1"; shift ;;
    esac
  done
  [ -n "$out" ] || usage "collect needs --out <dir>"

  if [ -z "$ref" ]; then
    ref="$(gh pr view --json url | jq -r '.url // empty')" && [ -n "$ref" ] \
      || fail "no pull request for the current branch; pass a PR number or URL"
  fi
  local target owner name repo pr
  target="$(bash "$HERE/../pr-story/story-target.sh" "$ref")" || exit 2
  owner="$(jq -r .owner <<<"$target")"; name="$(jq -r .repo <<<"$target")"; pr="$(jq -r .number <<<"$target")"
  repo="$owner/$name"

  local tmp; tmp="$(mktemp -d -t dtk-pr-threads.XXXXXX)" || fail "cannot create a temp dir"
  # shellcheck disable=SC2064  # the path is final here, and $tmp is gone when the trap runs
  trap "rm -rf '$tmp'" EXIT

  gh api user > "$tmp/me" || fail "cannot read the gh user"
  gh pr view "$pr" --repo "$repo" --json number,state,author,headRefName,headRefOid,baseRefName > "$tmp/pr" \
    || fail "cannot read $repo#$pr"
  graphql_pages "$owner" "$name" "$pr" "$THREADS_QUERY"  > "$tmp/threads"  || fail "cannot read the review threads of $repo#$pr"
  graphql_pages "$owner" "$name" "$pr" "$REVIEWS_QUERY"  > "$tmp/reviews"  || fail "cannot read the reviews of $repo#$pr"
  graphql_pages "$owner" "$name" "$pr" "$COMMENTS_QUERY" > "$tmp/comments" || fail "cannot read the comments of $repo#$pr"
  gh pr diff "$pr" --repo "$repo" --color never > "$tmp/pr.diff" || fail "cannot read the diff of $repo#$pr"

  jq -n --arg repo "$repo" --arg reviewer "$reviewer" \
    --slurpfile me "$tmp/me" --slurpfile pr "$tmp/pr" --slurpfile threads "$tmp/threads" \
    --slurpfile reviews "$tmp/reviews" --slurpfile comments "$tmp/comments" \
    "$ITEMS_JQ" > "$tmp/untrusted.json" || fail "unexpected answer from GitHub for $repo#$pr"

  # A person is trusted with write access to the repo; an error means no. A bot is trusted, and a
  # deleted account never is. An item is trusted when everyone in it, apart from the user, is.
  local login permission
  while IFS= read -r login; do
    permission="$(gh api "repos/$repo/collaborators/$login/permission" 2>/dev/null </dev/null | jq -r '.permission // empty' 2>/dev/null)"
    case "$permission" in admin|write) printf '%s\n' "$login" ;; esac
  done < <(jq -r '[.items[].people[] | select(.type != "Bot" and .login != "ghost") | .login] | unique[]' "$tmp/untrusted.json") \
    > "$tmp/trusted"
  jq --rawfile trusted "$tmp/trusted" '
    ($trusted | split("\n")) as $ok
    | .items |= map(.trusted = all(.people[]; .type == "Bot" or (.login as $l | any($ok[]; . == $l)))
                    | del(.people))' \
    "$tmp/untrusted.json" > "$tmp/items.json" || fail "cannot build items.json"

  mkdir -p "$out" && mv "$tmp/pr.diff" "$out/pr.diff" && mv "$tmp/items.json" "$out/items.json" \
    || fail "cannot write to $out"
  printf '%s\n' "$out/items.json"
}

cmd_reply() {
  local pr="" repo="" item="" body_file=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo)      repo="${2:-}"; shift; shift || usage "--repo needs a value" ;;
      --item)      item="${2:-}"; shift; shift || usage "--item needs a value" ;;
      --body-file) body_file="${2:-}"; [ -f "$body_file" ] || usage "no such file: $body_file"; shift 2 ;;
      -*)          usage "unknown option: $1" ;;
      *)           [ -z "$pr" ] || usage "unexpected argument: $1"; pr="$1"; shift ;;
    esac
  done
  is_number "$pr" || usage "reply needs a PR number"
  is_repo "$repo" || usage "reply needs --repo <owner/repo>"
  [[ "$item" =~ ^(thread|review|comment)-[0-9]+$ ]] || usage "'$item' is not an item id from items.json"

  local payload
  payload="$(cat -- "${body_file:-/dev/stdin}" | jq -Rs '{body: .}')" || fail "cannot read the reply body"
  jq -e '.body | test("\\S")' >/dev/null <<<"$payload" || usage "the reply body is empty"

  # A thread reply hangs from the thread's first comment, and the route needs the PR number too.
  local route="repos/$repo/pulls/$pr/comments/${item#thread-}/replies"
  if [ "${item%%-*}" != thread ]; then
    route="repos/$repo/issues/$pr/comments"
    payload="$(jq --arg item "$item" '.body += "\n\n<!-- dtk:address-review re:\($item) -->"' <<<"$payload")"
  fi
  local answer
  answer="$(gh api -X POST "$route" --input - <<<"$payload")" || fail "the reply to $item was not posted"
  jq -r '.html_url' <<<"$answer"
}

cmd_resolve() {
  { [ $# = 1 ] && [ -n "$1" ]; } || usage "resolve needs one thread id"
  gh api graphql -f id="$1" -f query='mutation($id:ID!){
    resolveReviewThread(input:{threadId:$id}){ thread{ id isResolved } } }' >/dev/null \
    || fail "thread $1 was not resolved"
}

cmd_rerequest() {
  local repo="" pr="" login=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) repo="${2:-}"; shift; shift || usage "--repo needs a value" ;;
      -*)     usage "unknown option: $1" ;;
      *)      if [ -z "$pr" ]; then pr="$1"; elif [ -z "$login" ]; then login="$1"; else usage "unexpected argument: $1"; fi; shift ;;
    esac
  done
  is_number "$pr" || usage "rerequest needs a PR number"
  is_repo "$repo" || usage "rerequest needs --repo <owner/repo>"
  [ -n "$login" ] || usage "rerequest needs a login"
  gh api -X POST "repos/$repo/pulls/$pr/requested_reviewers" -f "reviewers[]=$login" >/dev/null \
    || fail "a new review was not requested from $login"
}

command -v jq >/dev/null || fail "jq is required"
command -v gh >/dev/null || fail "gh is required"

cmd="${1:-}"; [ $# -gt 0 ] && shift
case "$cmd" in
  collect|reply|resolve|rerequest) "cmd_$cmd" "$@" ;;
  "") usage ;;
  *)  usage "unknown command: $cmd" ;;
esac
