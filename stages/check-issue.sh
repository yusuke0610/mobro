#!/usr/bin/env bash
# PR を作るか足す直前に、issue がまだ open かを読み取りトークンで確かめる。
# 実行の間や、mobro publish を呼ぶまでの間に、別の PR で解決していることがある。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

# PR をマージすると issue も閉じるので、先に PR を見て、理由を正しく伝える。
[ -z "${PR_NUMBER:-}" ] || require_open_pr
get_open_issue /tmp/issue.json
