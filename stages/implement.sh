#!/usr/bin/env bash
# Claude に実装させる。渡す秘密は Claude の鍵だけで、GitHub のトークンは渡さない。
set -euo pipefail
# shellcheck source=stages/target.sh
. /mobro/stages/target.sh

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

# 検査の命令は対象ごとに違うので、決めたものを許す。Claude Code は && などで区切った
# 一つずつを許可と照らすので、分けておかないと、一部だけを試したときに断られる。
# 最後の引数が場所（./... や tests/）なら外す。範囲を絞って試せるようにするため。
allowed=()
if [ -n "$VERIFY_CMD" ]; then
  verify="終える前に \`$VERIFY_CMD\` を実行し、失敗したら直す。関係する部分だけを先に確かめてもよい。"
  allowed+=("Bash($VERIFY_CMD)")
  while IFS= read -r part; do
    # 命令の中に * があると、後ろの「 *」は引数なしの形に合わないので、両方を許す。
    [ -z "$part" ] || allowed+=("Bash($part)" "Bash($part *)")
  done < <(sed -E 's/[[:space:]]*(&&|\|\||[;|])[[:space:]]*/\n/g' <<<"$VERIFY_CMD" \
    | sed -E 's#([[:space:]]+(\.[^[:space:]]*|/[^[:space:]]*|[^[:space:]]*/))+$##')
else
  verify="このリポジトリには、動かせる検査が無い。変更を読み返して確かめ、動かして確かめていないことをまとめに書く。"
fi
# 引用符で囲まないと、命令の中の & が {{VERIFY}} に化ける。
prompt=${prompt//'{{VERIFY}}'/"$verify"}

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
