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
# 日時をパッチの作成時刻に固定する。push の後で失敗しても、やり直しが同じコミットになる。
GIT_AUTHOR_DATE="$(stat -c %Y /patch/change.patch) +0000"
export GIT_AUTHOR_DATE GIT_COMMITTER_DATE=$GIT_AUTHOR_DATE
git -c user.name=mobro -c user.email=mobro@localhost \
  commit --quiet -m "$title" -m "Refs #$ISSUE"
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  push "https://github.com/$REPO.git" "HEAD:refs/heads/$branch"

{
  printf 'Closes #%s\n\n' "$ISSUE"
  # Claude も同じ行を書くことがあるので、重ねない。
  sed "/^Closes #$ISSUE\$/d" /claude/summary.md | sed '/./,$!d'
  printf '\n\n---\nmobro が作成しました（実行ID: %s）\n' "$RUN_ID"
} >/tmp/body.md
jq -n --arg title "$title" --arg head "$branch" --arg base "$base" --rawfile body /tmp/body.md \
  '{title: $title, head: $head, base: $base, body: $body}' \
  | gh api "repos/$REPO/pulls" --input - --jq .html_url
