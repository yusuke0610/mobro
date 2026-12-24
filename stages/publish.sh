#!/usr/bin/env bash
# 検査済みのパッチを push し、PR を作る。PR の続きなら、同じ PR にコミットを足す。
# 書き込みトークンを持つので、対象のコードは実行しない。
set -euo pipefail

branch=${PR_BRANCH:-mobro/issue-$ISSUE-$RUN_ID}
title=$(jq -r .title /input/issue.json)
base=$(git -C /input/src rev-parse --abbrev-ref HEAD)

git clone --quiet /input/src /tmp/repo
cd /tmp/repo
git switch --quiet -C "$branch"
git apply --index /patch/change.patch
# 日時をパッチの作成時刻に固定する。push の後で失敗しても、やり直しが同じコミットになる。
GIT_AUTHOR_DATE="$(stat -c %Y /patch/change.patch) +0000"
export GIT_AUTHOR_DATE GIT_COMMITTER_DATE=$GIT_AUTHOR_DATE
git -c user.name=mobro -c user.email=mobro@localhost \
  commit --quiet -m "$title${PR_NUMBER:+（PR #$PR_NUMBER の修正）}" -m "Refs #$ISSUE"
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  push "https://github.com/$REPO.git" "HEAD:refs/heads/$branch" || {
  # 上書きはしない。誰かが足した変更を消さないため。
  [ -z "${PR_NUMBER:-}" ] || echo "PR #$PR_NUMBER に、直している間に別の変更が加わったのかもしれません。その場合は、PR にした実行の continue からやり直してください。"
  exit 1
} >&2

{
  [ -n "${PR_NUMBER:-}" ] || printf 'Closes #%s\n\n' "$ISSUE"
  # Claude も同じ行を書くことがあるので、重ねない。
  sed "/^Closes #$ISSUE\$/d" /claude/summary.md | sed '/./,$!d'
  printf '\n\n---\n'
  # 検査が無いことや、外した検査があることを、PR を読む人に隠さない。
  if [ -n "${VERIFY_CMD+x}" ]; then
    checks=${VERIFY_CMD:+"\`\` $VERIFY_CMD \`\`"}
    printf '検査: %s%s\n\n' "${checks:-**なし。動くことは確かめていません**}" "${PLAN_NOTES:+（$PLAN_NOTES）}"
  fi
  printf 'mobro が作成しました（実行ID: %s）\n' "$RUN_ID"
} >/tmp/body.md

# PR の説明は人が直していることがあるので書き換えず、直した内容をコメントで伝える。
if [ -n "${PR_NUMBER:-}" ]; then
  jq -n --rawfile body /tmp/body.md '{body: $body}' \
    | gh api "repos/$REPO/issues/$PR_NUMBER/comments" --input - --jq '"コメント: " + .html_url'
  echo "https://github.com/$REPO/pull/$PR_NUMBER"
  exit 0
fi
jq -n --arg title "$title" --arg head "$branch" --arg base "$base" --rawfile body /tmp/body.md \
  '{title: $title, head: $head, base: $base, body: $body}' \
  | gh api "repos/$REPO/pulls" --input - --jq .html_url
