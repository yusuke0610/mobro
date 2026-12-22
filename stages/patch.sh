#!/usr/bin/env bash
# 作業ツリーと元のコミットの差をパッチにする。秘密もネットワークも渡さない。
set -euo pipefail

# /tree/.git は前の工程が書き換えられるので使わない。/input から作った git の側で比べる。
git clone --quiet --no-checkout /input/src /tmp/base
g() { git --git-dir=/tmp/base/.git --work-tree=/tree "$@"; }
cd /tree
g add -A
g diff --cached --binary --full-index --no-ext-diff --no-textconv HEAD >/patch/change.patch
[ -s /patch/change.patch ] || { echo "変更がありません" >&2; exit 1; }
g diff --cached --no-ext-diff --no-textconv --stat HEAD | tee /patch/change.stat

# GitHub は CI の定義の push に、Contents とは別の権限を求める。権限の有無は
# push するまで分からないので、止めずに知らせる。
if g diff --cached --name-only HEAD | grep -q '^\.github/workflows/'; then
  echo "警告: .github/workflows/ を変えています。PR にするには、書き込みトークンの Workflows も Read and write にしてください"
fi
