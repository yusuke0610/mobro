#!/usr/bin/env bash
# Claude に実装させる。渡す秘密は Claude の鍵だけで、GitHub のトークンは渡さない。
set -euo pipefail

cd /tree
prompt=$(cat /mobro/prompts/implement.md)
prompt=${prompt//'{{VERIFY_CMD}}'/$VERIFY_CMD}

# dontAsk は、許可した道具のほかを確認せずに断る。確認を飛ばすモードではない（ADR 0002）。
# 利用者設定は読まない。/home/mobro は実行をまたいで残り、前の回が書き換えうるため。
rc=0
{
  printf '%s\n\n<issue number="%s">\n' "$prompt" "$ISSUE"
  cat /input/issue.md
  printf '\n</issue>\n'
} | timeout "${IMPLEMENT_TIMEOUT:-3600}" claude -p \
  --permission-mode dontAsk \
  --setting-sources project \
  --strict-mcp-config \
  --allowedTools "Read,Edit,Write,Glob,Grep,Bash(make *),Bash(git status *),Bash(git diff *),Bash(git log *)" \
  --output-format stream-json --verbose \
  | tee /out/events.jsonl || rc=$?

[ "$rc" -ne 124 ] || { echo "制限時間を超えました" >&2; exit "$rc"; }
[ "$rc" -eq 0 ] || exit "$rc"
jq -se 'map(select(.type == "result")) | last | .is_error == false' /out/events.jsonl >/dev/null \
  || { echo "Claude が成功の結果を返していません" >&2; exit 1; }
jq -rs 'map(select(.type == "result")) | last | .result // ""' /out/events.jsonl >/out/summary.md
