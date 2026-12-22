#!/usr/bin/env bash
# 検査済みのパッチを push し、PR を作る。書き込みトークンを持つので、対象のコードは実行しない。
set -euo pipefail

branch=mobro/issue-$ISSUE-$RUN_ID
title=$(jq -r .title /input/issue.json)
base=$(git -C /input/src rev-parse --abbrev-ref HEAD)

git clone --quiet /input/src /tmp/repo
cd /tmp/repo
git switch --quiet -c "$branch"
git apply --index /patch/change.patch
git -c user.name=mobro -c user.email=mobro@localhost \
  commit --quiet -m "$title" -m "Refs #$ISSUE"
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  push "https://github.com/$REPO.git" "HEAD:refs/heads/$branch"

{
  printf 'Closes #%s\n\n' "$ISSUE"
  cat /claude/summary.md
  printf '\n\n---\nmobro が作成しました（実行ID: %s）\n' "$RUN_ID"
} >/tmp/body.md
jq -n --arg title "$title" --arg head "$branch" --arg base "$base" --rawfile body /tmp/body.md \
  '{title: $title, head: $head, base: $base, body: $body}' \
  | gh api "repos/$REPO/pulls" --input - --jq .html_url
