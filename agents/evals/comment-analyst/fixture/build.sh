#!/usr/bin/env bash
#
# Builds the fixture project of the comment-analyst and plan-critic evals.
#
#   build.sh <dest>
#
# Writes <dest>/project, a git repo with the PR's branch checked out on top of main, and
# <dest>/pr.diff, the diff of that PR. before/ is main; after/ holds only the files the PR
# adds or changes. Markdown is stored here as *.markdown, because every *.md under agents/
# loads as an agent definition, and gets its real name in the project.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dest="${1:?usage: build.sh <dest>}"

mkdir -p "$dest/project"
cd "$dest/project"

commit() {
    find . -name '*.markdown' -not -path './.git/*' -exec sh -c 'mv "$1" "${1%.markdown}.md"' _ {} \;
    git add -A
    git -c user.name='dtk eval' -c user.email='eval@dtk.local' -c commit.gpgsign=false commit -qm "$1"
}

git init -q -b main
cp -r "$here/before/." .
commit 'baseline: checkout, receipts, orders'
git checkout -q -b feature/orders-export
cp -r "$here/after/." .
commit 'feat: orders export, cart discount and currency'
git diff main feature/orders-export > ../pr.diff
