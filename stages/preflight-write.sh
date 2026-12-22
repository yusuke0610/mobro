#!/usr/bin/env bash
# 書き込みトークンで push と PR 作成ができるかを、何も変えずに確かめる。
# 実装と検査を済ませてから権限の不足で落ちるのを防ぐ。対象のコードは取得も実行もしない。
set -euo pipefail
# shellcheck source=stages/lib.sh
. /mobro/stages/lib.sh

probe=mobro/permission-check
git init --quiet /tmp/probe
cd /tmp/probe
git -c user.name=mobro -c user.email=mobro@localhost commit --quiet --allow-empty -m probe
# shellcheck disable=SC2016
git -c credential.helper= \
  -c credential.helper='!f() { echo username=x-access-token; echo "password=$GH_TOKEN"; }; f' \
  push --quiet --dry-run "https://github.com/$REPO.git" "HEAD:refs/heads/$probe" || {
  echo "MOBRO_GITHUB_WRITE_TOKEN で $REPO に push できません。"
  echo "トークンの Repository access に $REPO を選び、Contents を Read and write にしてください。"
  exit 1
} >&2

# 無いブランチどうしの PR を頼む。作られることはなく、権限があれば 422、無ければ 403 が返る。
status=$(gh api -i "repos/$REPO/pulls" -f title=probe -f "head=$probe" -f "base=$probe-base" \
  2>/dev/null | sed -n '1s/^[^ ]* \([0-9]*\).*/\1/p') || true
case $status in
  422) echo "push と PR 作成の権限があります" ;;
  403 | 404)
    echo "MOBRO_GITHUB_WRITE_TOKEN で $REPO に PR を作れません。" >&2
    echo "トークンの Pull requests を Read and write にしてください。" >&2
    exit 1 ;;
  *) echo "PR 作成の権限を確かめられませんでした（HTTP ${status:-応答なし}）" >&2; exit 1 ;;
esac
warn_expiry MOBRO_GITHUB_WRITE_TOKEN
