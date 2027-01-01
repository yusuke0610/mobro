# shellcheck shell=bash
# フックの共通部分。利用者の Mac でも動くので、bash 3.2 で動く書き方にする。

# mobro が開いた Claude（チャットと implement の工程）では動かさない。
[ -z "${MOBRO_SESSION:-}" ] || exit 0

cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
mkdir -p .build/hook
# start.sh がクラウドで入れた道具を先に使う。
PATH=$PWD/.build/tools:$PATH

# 検査に関わるファイルの中身を 1 つの値にする。コミットしたかどうかでは変わらない。
# 利用者の git add の状態に触れないよう、別のインデックスを使う。
fingerprint() {
  local -x GIT_INDEX_FILE=$PWD/.build/hook/index
  git read-tree --empty
  git add -A -- bin cmd stages tests prompts go.mod flake.lock .claude
  git write-tree
}
