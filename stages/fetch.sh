#!/usr/bin/env bash
# 読み取りトークンで、対象の clone と issue を取る。対象のコードは実行しない。
set -euo pipefail

# トークンは環境変数から都度読ませ、.git/config には残さない（後の工程が /input を読む）。
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  clone "https://github.com/$REPO.git" /input/src

gh api "repos/$REPO/issues/$ISSUE" >/input/issue.json
jq -e 'has("pull_request") | not' /input/issue.json >/dev/null \
  || { echo "#$ISSUE は issue ではなく PR です" >&2; exit 1; }
jq -e '.state == "open"' /input/issue.json >/dev/null \
  || { echo "#$ISSUE は open ではありません" >&2; exit 1; }
jq -r '"# " + .title + "\n\n" + (.body // "")' /input/issue.json >/input/issue.md

echo "base: $(git -C /input/src rev-parse HEAD)"
echo "issue: $(jq -r .title /input/issue.json)"
