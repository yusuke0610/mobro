#!/usr/bin/env bash
# Claude に実装させる。渡す秘密は Claude の鍵だけで、GitHub のトークンは渡さない。
set -euo pipefail

cd /tree
# /tree で動かした会話を Claude Code が置く場所。
sessions=$HOME/.claude/projects/-tree
resume=()
if [ -n "${RESUME_ID:-}" ]; then
  # 会話は前の実行の記録から戻す。元の会話は書き換えず、枝分かれさせる。
  mkdir -p "$sessions"
  cp /parent/claude/session.jsonl "$sessions/$RESUME_ID.jsonl"
  resume=(--resume "$RESUME_ID" --fork-session)
  prompt=$(cat "/mobro/prompts/continue${PR_NUMBER:+-pr}.md")
else
  prompt=$(cat /mobro/prompts/implement.md)
fi
prompt=${prompt//'{{VERIFY_CMD}}'/$VERIFY_CMD}

# 検査コマンドは対象ごとに違うので、.env で決めたものを許す。Claude Code は && などで
# 区切った一つずつを許可と照らすので、分けておかないと、一部だけを試したときに断られる。
allowed=("Bash($VERIFY_CMD)")
while IFS= read -r part; do
  [ -z "$part" ] || allowed+=("Bash($part *)")
done < <(sed -E 's/[[:space:]]*(&&|\|\||[;|])[[:space:]]*/\n/g' <<<"$VERIFY_CMD")

# dontAsk は、許可した道具のほかを確認せずに断る。確認を飛ばすモードではない（ADR 0002）。
# 利用者設定は読まない。/home/mobro は実行をまたいで残り、前の回が書き換えうるため。
rc=0
{
  printf '%s\n\n' "$prompt"
  if [ -n "${RESUME_ID:-}" ]; then
    cat /request/request.md
  else
    printf '<issue number="%s">\n' "$ISSUE"
    cat /input/issue.md
    printf '\n</issue>\n'
  fi
} | timeout "${IMPLEMENT_TIMEOUT:-3600}" claude -p "${resume[@]}" \
  --permission-mode dontAsk \
  --setting-sources project \
  --strict-mcp-config \
  --allowedTools "Read,Edit,Write,Glob,Grep,Bash(make *),Bash(git status *),Bash(git diff *),Bash(git log *)" \
    "${allowed[@]}" \
  --output-format stream-json --verbose \
  | tee /out/events.jsonl || rc=$?

# 続きから再開できるよう、会話を実行の記録に残す。無くても、この実行は続けられる。
id=$(jq -Rr 'fromjson? | .session_id? // empty' /out/events.jsonl | tail -n 1)
cp "$sessions/$id.jsonl" /out/session.jsonl || echo "会話を残せませんでした" >&2

[ "$rc" -ne 124 ] || { echo "制限時間を超えました" >&2; exit "$rc"; }
[ "$rc" -eq 0 ] || exit "$rc"
jq -se 'map(select(.type == "result")) | last | .is_error == false' /out/events.jsonl >/dev/null \
  || { echo "Claude が成功の結果を返していません" >&2; exit 1; }
jq -rs 'map(select(.type == "result")) | last | .result // ""' /out/events.jsonl >/out/summary.md
