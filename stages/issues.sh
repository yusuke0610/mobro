#!/usr/bin/env bash
# 読み取りトークンで、open な issue の一覧か、1 件の本文を出す。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

if [ -n "$ISSUE" ]; then
  get_issue /tmp/issue.json
  jq -r '"#\(.number) \(.title)（\(.state)）\n\(.html_url)\n\n\(.body // "")"' /tmp/issue.json
else
  gh api --paginate "repos/$REPO/issues?state=open&per_page=100" \
    --jq '.[] | select(has("pull_request") | not) | "#\(.number) \(.title)"'
fi
