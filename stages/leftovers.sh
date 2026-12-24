#!/usr/bin/env bash
# 案を試したあとの作業ツリーから、命令が作ったものと書き換えたものを調べる。
# 秘密もネットワークも渡さず、対象のコードも動かさない。
set -euo pipefail

# patch と同じく、試したコードが書き換えられる /check/.git は使わない。
git clone --quiet --no-checkout /input/src /tmp/base
g() { git --git-dir=/tmp/base/.git --work-tree=/check "$@"; }
list() { jq -Rs 'split("\u0000") | map(select(. != ""))'; }
cd /check
g reset --quiet
g ls-files -z --others --exclude-standard --directory --no-empty-directory | list >/tmp/generated
g diff -z --name-only --no-ext-diff | list >/tmp/rewritten
jq -n --slurpfile g /tmp/generated --slurpfile r /tmp/rewritten \
  '{generated: $g[0], rewritten: $r[0]}' >/out/leftovers.json
