# GitHub のトークンを使う工程で共有する。「警告: 」で始まる行は bin/mobro が画面にも出す。
# shellcheck shell=bash

# トークンの期限が近ければ知らせる。期限の無いトークンではヘッダーが無いので黙る。
warn_expiry() {
  local name=$1 expires left
  expires=$(gh api -i user 2>/dev/null | tr -d '\r' \
    | sed -n 's/^github-authentication-token-expiration: //Ip') || true
  [ -n "$expires" ] || return 0
  left=$((($(date -d "$expires" +%s) - $(date +%s)) / 86400))
  [ "$left" -ge 7 ] || echo "警告: $name の期限まであと $left 日です（${expires}）"
}

# issue を書き出す。読めないときは、確かめる場所を出して失敗する。
get_issue() {
  local out=$1 error
  error=$(gh api "repos/$REPO/issues/$ISSUE" 2>&1 >"$out") || {
    echo "$error"
    case $error in
      *'HTTP 404'* | *'HTTP 410'*) echo "$REPO に issue #$ISSUE が見つかりません。番号を確かめてください。" ;;
      *'HTTP 401'* | *'HTTP 403'*)
        echo "MOBRO_GITHUB_READ_TOKEN で issue を読めません。"
        echo "トークンの期限と、Issues が Read-only かを確かめてください。" ;;
    esac
    return 1
  } >&2
}

# PR が open でなければ失敗する。読み取りトークンで足りるよう、issue の API で見る。
require_open_pr() {
  local state
  state=$(gh api "repos/$REPO/issues/$PR_NUMBER" --jq .state) \
    || { echo "PR #$PR_NUMBER を読めません" >&2; return 1; }
  [ "$state" = open ] \
    || { echo "PR #$PR_NUMBER は open ではありません。マージしたあとの直しは、新しい issue にしてください" >&2; return 1; }
}

# issue を書き出す。読めないとき、PR のとき、open でないときは失敗する。
get_open_issue() {
  local out=$1
  get_issue "$out" || return 1
  jq -e 'has("pull_request") | not' "$out" >/dev/null \
    || { echo "#$ISSUE は issue ではなく PR です" >&2; return 1; }
  jq -e '.state == "open"' "$out" >/dev/null \
    || { echo "#$ISSUE は open ではありません" >&2; return 1; }
}

echo $1 # わざと落とす
