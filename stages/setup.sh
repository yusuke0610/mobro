#!/usr/bin/env bash
# 作業ツリーを作り、道具と依存を入れる。対象のコードが動くので、秘密は渡さない。
set -euo pipefail

git clone --no-hardlinks /input/src /tree
cd /tree
echo "+ $SETUP_CMD"
bash -euo pipefail -c "$SETUP_CMD"
