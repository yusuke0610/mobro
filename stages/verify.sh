#!/usr/bin/env bash
# 元のコミットにパッチだけを当てて検査する。作業ツリーに残ったものに頼った成功を防ぐ。
# inspect が案を試すとき（TRY）は、パッチを当てない。
set -euo pipefail
# shellcheck source=stages/target.sh
. /mobro/stages/target.sh

git clone --quiet --no-hardlinks /input/src /check
cd /check
setup_limit=0 verify_limit=0
if [ -n "${TRY:-}" ]; then
  # 検査は、Claude Code が 1 つの命令を待てる 10 分に収めさせる。
  setup_limit=1800 verify_limit=600
else
  git apply --index /patch/change.patch
fi
run "$SETUP_CMD" "$setup_limit"
run "$VERIFY_CMD" "$verify_limit"
[ -n "$VERIFY_CMD" ] || echo "検査の命令はありません"
