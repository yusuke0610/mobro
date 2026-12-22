#!/usr/bin/env bash
# PR を作る直前に、issue がまだ open かを読み取りトークンで確かめる。
# 実行の間や、mobro publish を呼ぶまでの間に、別の PR で解決していることがある。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

get_open_issue /tmp/issue.json
