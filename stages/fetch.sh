#!/usr/bin/env bash
# 読み取りトークンで、対象の clone と issue を取る。対象のコードは実行しない。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

# トークンは環境変数から都度読ませ、.git/config には残さない（後の工程が /input を読む）。
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  clone "https://github.com/$REPO.git" /input/src || {
  echo "MOBRO_GITHUB_READ_TOKEN で $REPO を clone できません。リポジトリ名と、"
  echo "トークンの Repository access に $REPO があり、Contents が Read-only かを確かめてください。"
  exit 1
} >&2

# PR の続きは、PR の今の状態から始める。
[ -z "${PR_BRANCH:-}" ] || git -C /input/src switch --quiet "$PR_BRANCH"
echo "base: $(git -C /input/src rev-parse HEAD)"
warn_expiry MOBRO_GITHUB_READ_TOKEN

# mobro inspect は issue を使わない。
[ -n "$ISSUE" ] || exit 0
get_open_issue /input/issue.json
jq -r '"# " + .title + "\n\n" + (.body // "")' /input/issue.json >/input/issue.md
echo "issue: $(jq -r .title /input/issue.json)"
