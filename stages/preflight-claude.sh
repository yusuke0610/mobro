#!/usr/bin/env bash
# Claude の鍵が使えるかを、道具を持たせない短い呼び出しで確かめる。
# 準備に時間を掛けてから、鍵の期限切れや利用上限で落ちるのを防ぐ。
set -euo pipefail

rc=0
out=$(echo 'ok とだけ返してください' | timeout 60 claude -p \
  --tools '' --setting-sources '' --strict-mcp-config --no-session-persistence \
  --system-prompt '短く答える' --output-format json) || rc=$?
if [ "$rc" -eq 0 ] && jq -e '.is_error == false' <<<"$out" >/dev/null 2>&1; then
  echo "Claude の鍵が使えます"
  exit 0
fi
{
  echo "Claude を呼び出せません（終了コード ${rc}）: $(jq -r '.result // empty' <<<"$out" 2>/dev/null || true)"
  echo ".env の CLAUDE_CODE_OAUTH_TOKEN か ANTHROPIC_API_KEY と、利用上限を確かめてください。"
} >&2
exit 1
