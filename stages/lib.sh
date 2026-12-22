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
