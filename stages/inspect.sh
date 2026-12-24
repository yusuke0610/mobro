#!/usr/bin/env bash
# 対象を読ませ、準備と検査の方法を決めさせる。渡す秘密は Claude の鍵だけ。
# 対象のコードも設定（フックなど）も動かさない。道具は読むものだけで、許可を足さないので、
# 読めるのは /src の下に限られる。issue は見せない。外から来た文に、動かす命令を決めさせない。
set -euo pipefail

cd /src
cat /mobro/prompts/inspect.md /out/history.md \
  | timeout 900 claude -p \
    --tools Read,Glob,Grep \
    --permission-mode dontAsk \
    --setting-sources '' \
    --strict-mcp-config \
    --no-session-persistence \
    --json-schema "$(cat /mobro/prompts/inspect.json)" \
    --output-format stream-json --verbose \
  | tee -a /out/events.jsonl

jq -se 'map(select(.type == "result")) | last | select(.is_error == false) | .structured_output // empty' \
  /out/events.jsonl >/out/plan.json || { echo "Claude が方法を返していません" >&2; exit 1; }
