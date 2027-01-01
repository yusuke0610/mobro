#!/usr/bin/env bash
# Claude が作業を終えるとき、前に通ったときからコードが変わっていれば検査を回す。
# 落ちたら結果を渡して 1 回だけ直させる。それでも落ちるなら、利用者に知らせて終える。
set -euo pipefail
# shellcheck source=.claude/hooks/lib.sh
. "$(dirname "$0")/lib.sh"

# 利用者の画面に出す。引用符や改行を含む文は渡さない。
tell() { printf '{"systemMessage":"%s"}\n' "$1"; }

now=$(fingerprint)
[ "$now" != "$(cat .build/hook/checked 2>/dev/null)" ] || exit 0
command -v jq >/dev/null || { tell "jq が無いので、検査を飛ばしました"; exit 0; }
again=$(jq -r '.stop_hook_active // false')

names='' pids='' skipped=''
# check <名前> <要る道具> <命令...>: 裏で動かす。道具が無ければ飛ばす。
check() {
  local name=$1 tool=$2
  shift 2
  if ! command -v "$tool" >/dev/null; then
    skipped="$skipped $name"
    return
  fi
  "$@" >".build/hook/$name.log" 2>&1 </dev/null &
  names="$names $name" pids="$pids $!"
}
check go go bash -c 'go vet ./... && go test ./...'
check run.sh go tests/run.sh
check shellcheck shellcheck shellcheck bin/mobro stages/*.sh tests/run.sh .claude/hooks/*.sh

failed=''
# shellcheck disable=SC2086
set -- $pids
for name in $names; do
  wait "$1" || failed="$failed $name"
  shift
done

if [ -z "$failed" ]; then
  echo "$now" >.build/hook/checked
  [ -z "$skipped" ] || tell "道具が無いので、飛ばした検査があります:$skipped"
  exit 0
fi
if [ "$again" = true ]; then
  tell "検査が落ちたままです:${failed}（記録は .build/hook/ にあります）"
  exit 0
fi
{
  echo "検査が落ちました。直してから終えてください。自分の変更と関係がなければ、直さずに、そのことを利用者に伝えてください。"
  for name in $failed; do
    printf '\n== %s（最後の 40 行。全文は .build/hook/%s.log）\n' "$name" "$name"
    tail -n 40 ".build/hook/$name.log"
  done
} >&2
exit 2
