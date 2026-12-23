#!/usr/bin/env bash
# 作業ツリーを作り、道具と依存を入れる。対象のコードが動くので、秘密は渡さない。
set -euo pipefail

git clone --no-hardlinks /input/src /tree
cd /tree
# 続きの実行では、前の実行の変更から始める。
[ ! -e /parent/patch/change.patch ] || git apply /parent/patch/change.patch
echo "+ $SETUP_CMD"
bash -euo pipefail -c "$SETUP_CMD"
