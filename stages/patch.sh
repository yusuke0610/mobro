#!/usr/bin/env bash
# 作業ツリーと元のコミットの差をパッチにする。秘密もネットワークも渡さない。
set -euo pipefail

# /tree/.git は前の工程が書き換えられるので使わない。/input から作った git の側で比べる。
git clone --quiet --no-checkout /input/src /tmp/base
g() { git --git-dir=/tmp/base/.git --work-tree=/tree "$@"; }
cd /tree
# 準備と検査が作るもの（node_modules など）は、対象の .gitignore に無くても入れない。
# あとから対象が管理し始めたものは、外すと変更を取りこぼすので外さない。
{
  printf '.\0'
  jq -rj '(.generated // [])[] | . + "\u0000"' /plan.json | while IFS= read -r -d '' path; do
    [ -n "$(g ls-tree -r --name-only HEAD -- "$path")" ] || printf ':(exclude,literal)%s\0' "$path"
  done
} | g add -A --pathspec-from-file=- --pathspec-file-nul
g diff --cached --binary --full-index --no-ext-diff --no-textconv HEAD >/patch/change.patch
[ -s /patch/change.patch ] || { echo "変更がありません" >&2; exit 1; }
g diff --cached --no-ext-diff --no-textconv --stat HEAD | tee /patch/change.stat

# GitHub は CI の定義の push に、Contents とは別の権限を求める。権限の有無は
# push するまで分からないので、止めずに知らせる。一覧を grep に渡すと、変更が多いとき、
# 名前に日本語があるとき、ほかへ移したときに見逃すので、git に場所を絞って聞く。
if ! g diff --cached --quiet HEAD -- .github/workflows/; then
  echo "警告: .github/workflows/ を変えています。PR にするには、書き込みトークンの Workflows も Read and write にしてください"
fi
