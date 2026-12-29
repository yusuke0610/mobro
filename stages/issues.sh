#!/usr/bin/env bash
# 読み取りトークンで、open な issue の一覧か、1 件の本文を出す。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

if [ -n "$ISSUE" ]; then
  get_issue /tmp/issue.json
  jq -r '"#\(.number) \(.title)（\(.state)）\n\(.html_url)\n\n\(.body // "")"' /tmp/issue.json
else
  # gh は誤りの本文を標準出力に出すので、読めたと分かってから画面に出す。
  error=$(gh api --paginate "repos/$REPO/issues?state=open&per_page=100" \
    --jq '.[] | select(has("pull_request") | not) | "#\(.number) \(.title)"' 2>&1 >/tmp/issues.txt) \
    || { explain_issue_error "$error" >&2; exit 1; }
  cat /tmp/issues.txt
fi
