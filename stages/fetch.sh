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

error=$(gh api "repos/$REPO/issues/$ISSUE" 2>&1 >/input/issue.json) || {
  echo "$error"
  case $error in
    *'HTTP 404'* | *'HTTP 410'*) echo "$REPO に issue #$ISSUE が見つかりません。番号を確かめてください。" ;;
    *'HTTP 401'* | *'HTTP 403'*)
      echo "MOBRO_GITHUB_READ_TOKEN で issue を読めません。"
      echo "トークンの期限と、Issues が Read-only かを確かめてください。" ;;
  esac
  exit 1
} >&2
jq -e 'has("pull_request") | not' /input/issue.json >/dev/null \
  || { echo "#$ISSUE は issue ではなく PR です" >&2; exit 1; }
jq -e '.state == "open"' /input/issue.json >/dev/null \
  || { echo "#$ISSUE は open ではありません" >&2; exit 1; }
jq -r '"# " + .title + "\n\n" + (.body // "")' /input/issue.json >/input/issue.md

echo "base: $(git -C /input/src rev-parse HEAD)"
warn_expiry MOBRO_GITHUB_READ_TOKEN
echo "issue: $(jq -r .title /input/issue.json)"
