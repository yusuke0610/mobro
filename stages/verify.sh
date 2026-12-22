#!/usr/bin/env bash
# 元のコミットにパッチだけを当てて検査する。作業ツリーに残ったものに頼った成功を防ぐ。
set -euo pipefail

git clone --quiet --no-hardlinks /input/src /check
cd /check
git apply --index /patch/change.patch
echo "+ $SETUP_CMD"
bash -euo pipefail -c "$SETUP_CMD"
echo "+ $VERIFY_CMD"
bash -euo pipefail -c "$VERIFY_CMD"
