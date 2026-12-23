#!/usr/bin/env bash
# docker を代役に差し替えた試験。権限の分け方（ADR 0002）が崩れたら落ちる。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/app" "$T/bin"
cp -R "$ROOT/bin" "$ROOT/cmd" "$ROOT/go.mod" "$ROOT/stages" "$ROOT/prompts" "$T/app/"
fail() { echo "FAIL: $*" >&2; exit 1; }

# 代役: 引数と、-e で名指しされた環境変数だけを、工程ごとに控える。
cat >"$T/bin/docker" <<'D'
#!/usr/bin/env bash
if [ "$1" = info ] && [ -n "${DOCKER_DOWN:-}" ]; then exit 1; fi
[ "$1" = run ] || exit 0
stage=$(basename "${!#}" .sh)
printf '%s\n' "$@" >"$CALLS/$stage.args"
env | grep -o '^[A-Z_]*=.*SECRET.*' >"$CALLS/$stage.env" || true
echo "RAW-$stage"
echo "警告: from-$stage"
for a in "$@"; do
  case $a in
    *:/out) echo '{"type":"result","is_error":false,"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"go test\u001b[2J ./..."}}]}' >"${a%:/out}/events.jsonl" ;;
  esac
done
if [ "$stage" = implement ]; then
  printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"直す\u001b[2J"},{"type":"tool_use","name":"Edit","input":{"file_path":"/tree/a.go"}}]}}'
fi
sleep "${STAGE_SLEEP:-0}"
[ "${FAIL_STAGE:-}" != "$stage" ] || exit 7
D
cat >"$T/bin/colima" <<'D'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$CALLS/colima.args"
D
chmod +x "$T/bin/docker" "$T/bin/colima"

cat >"$T/app/.env" <<'D'
ANTHROPIC_API_KEY=SECRET-claude
MOBRO_GITHUB_READ_TOKEN=SECRET-read
MOBRO_GITHUB_WRITE_TOKEN=SECRET-write
MOBRO_OWNER=someone
D

export CALLS=$T/calls
mobro() { rm -rf "$CALLS"; mkdir "$CALLS"; PATH="$T/bin:$PATH" "$T/app/bin/mobro" "$@"; }
has() { grep -qxF -- "$2" "$CALLS/$1.args" || fail "$1 に $2 がない"; }
secret() { [ "$(cat "$CALLS/$1.env")" = "$2" ] || fail "$1 に渡った秘密が違う: $(cat "$CALLS/$1.env")"; }

mobro run thing 12 >/dev/null
for s in preflight-claude preflight-write fetch setup implement patch verify check-issue publish; do
  has "$s" --cap-drop
  has "$s" ALL
  has "$s" no-new-privileges
  has "$s" REPO=someone/thing
  ! grep -q -e docker.sock -e privileged -e SECRET "$CALLS/$s.args" || fail "$s の引数に渡してはいけないものがある"
done
secret preflight-claude ANTHROPIC_API_KEY=SECRET-claude
secret preflight-write GH_TOKEN=SECRET-write
secret fetch GH_TOKEN=SECRET-read
secret setup ''
secret implement ANTHROPIC_API_KEY=SECRET-claude
secret patch ''
secret verify ''
secret check-issue GH_TOKEN=SECRET-read
secret publish GH_TOKEN=SECRET-write
has patch none
! grep -rqE 'dangerously|bypassPermissions' "$ROOT/bin" "$ROOT/cmd" "$ROOT/stages" || fail "権限確認を飛ばしている"
echo "ok: 秘密と制限"

sleep 1
mobro run thing 12 --dry-run >/dev/null
[ -e "$CALLS/verify.args" ] && [ ! -e "$CALLS/publish.args" ] || fail "dry-run が publish を呼んだ"
[ -e "$CALLS/preflight-claude.args" ] || fail "dry-run が Claude の鍵を確かめない"
[ ! -e "$CALLS/preflight-write.args" ] || fail "dry-run が書き込みトークンを使った"
echo "ok: dry-run"

sleep 1
if FAIL_STAGE=setup mobro run thing 12 --dry-run >/dev/null 2>&1; then fail "失敗した工程を見逃した"; fi
[ ! -e "$CALLS/implement.args" ] || fail "失敗のあとに進んだ"
echo "ok: 失敗で止まる"

MOBRO_COLIMA_PROFILE=x HOME=$(cd "$T" && pwd -P) mobro build >/dev/null
[ ! -e "$CALLS/colima.args" ] || fail "docker に繋がるのに VM を起動した"
DOCKER_DOWN=1 MOBRO_COLIMA_PROFILE=x HOME=$(cd "$T" && pwd -P) mobro build >/dev/null
has colima x
has colima --activate=false
if DOCKER_DOWN=1 MOBRO_COLIMA_PROFILE='' mobro build >/dev/null 2>&1; then fail "docker に繋がらないのに進んだ"; fi
[ ! -e "$CALLS/colima.args" ] || fail "flake の環境の外で VM を起動した"
echo "ok: VM の起動"

sleep 1
out=$(mobro run thing 12 --dry-run)
! grep -q -e RAW- -e '"type"' -e $'\033' <<<"$out" || fail "生のログか制御文字が画面に出た"
grep -qF 'Claude: 直す' <<<"$out" || fail "Claude の発言が画面に出ない"
grep -qxF '    - Edit a.go' <<<"$out" || fail "Claude の使った道具が画面に出ない"
grep -qxF '    警告: from-fetch' <<<"$out" || fail "警告が画面に出ない"
! grep -q -e from-setup -e from-verify <<<"$out" || fail "対象のコードの出力を警告として出した"
grep -qF -- '- Bash go test' <<<"$out" || fail "断られた操作が画面に出ない"
grep -qx RAW-setup "$T"/app/runs/*/logs/setup.log || fail "ログがファイルに残っていない"
sleep 1
out=$(mobro run thing 12 --dry-run --verbose)
grep -qx RAW-setup <<<"$out" || fail "--verbose で生のログが出ない"
for s in setup implement; do
  sleep 1
  if out=$(FAIL_STAGE=$s mobro run thing 12 --dry-run 2>&1); then fail "$s の失敗を見逃した"; fi
  grep -qx "RAW-$s" <<<"$out" || fail "$s が失敗したのにログの最後が出ない"
done
echo "ok: 画面の出力"

sleep 1
for s in preflight-claude preflight-write; do
  if FAIL_STAGE=$s mobro run thing 12 >/dev/null 2>&1; then fail "$s の失敗を見逃した"; fi
  [ ! -e "$CALLS/fetch.args" ] || fail "$s が失敗したのに進んだ"
  [ -e "$CALLS/preflight-write.args" ] || fail "$s が失敗して残りを確かめなかった"
  sleep 1
done
sleep 1
if out=$(FAIL_STAGE=publish mobro run thing 12 2>&1); then fail "publish の失敗を見逃した"; fi
id=$(sed -n 's/.*mobro publish \([^ ]*\) .*/\1/p' <<<"$out")
[ -n "$id" ] || fail "publish のやり直し方が出ない"
echo '{"number":12,"repository_url":"https://api.github.com/repos/someone/thing"}' >"$T/app/runs/$id/input/issue.json"
if FAIL_STAGE=check-issue mobro publish "$id" >/dev/null 2>&1; then fail "閉じた issue を PR にした"; fi
[ ! -e "$CALLS/publish.args" ] || fail "閉じた issue なのに publish に進んだ"
mobro publish "$id" >/dev/null
[ "$(ls "$CALLS")" = "$(printf '%s\n' check-issue.args check-issue.env publish.args publish.env)" ] || fail "publish のほかの工程も動いた"
has publish REPO=someone/thing
has publish ISSUE=12
secret publish GH_TOKEN=SECRET-write
if mobro publish "$id" >/dev/null 2>&1; then fail "同じ実行を 2 回 PR にした"; fi
sleep 1
if out=$(FAIL_STAGE=verify mobro run thing 12 --dry-run 2>&1); then fail "verify の失敗を見逃した"; fi
id=$(sed -n 's|^ログ: .*/runs/\(.*\)/logs$|\1|p' <<<"$out")
[ -n "$id" ] || fail "ログの場所が出ない"
if mobro publish "$id" >/dev/null 2>&1; then fail "検査を通っていない実行を PR にした"; fi
if mobro publish ../x >/dev/null 2>&1; then fail "実行ID でないものを受け取った"; fi
echo "ok: 権限の確認と publish のやり直し"

echo 'MOBRO_OWNER=github_pat_SECRET' >>"$T/app/.env"
if out=$(mobro run thing 12 2>&1); then fail "MOBRO_OWNER の誤りを見逃した"; fi
! grep -q SECRET <<<"$out" || fail "MOBRO_OWNER の値が画面に出た"
echo "ok: 鍵を画面に出さない"

sed -i.bak '/^MOBRO_OWNER=github_pat/d' "$T/app/.env"
mobro issues thing >/dev/null
has issues REPO=someone/thing
secret issues GH_TOKEN=SECRET-read
cat >"$T/bin/claude" <<'D'
#!/usr/bin/env bash
printf '%s\n' "$@" >"$CALLS/chat.args"
env | grep SECRET >"$CALLS/chat.env" || true
D
chmod +x "$T/bin/claude"
if mobro </dev/null >/dev/null 2>&1; then fail "端末でないのにチャットを開いた"; fi
# 端末が要るので、script で疑似端末を作る。引数の形が macOS と Linux で違う。
rm -rf "$CALLS"; mkdir "$CALLS"
if [ "$(uname)" = Darwin ]; then
  PATH="$T/bin:$PATH" script -q /dev/null "$T/app/bin/mobro" </dev/null >/dev/null
else
  PATH="$T/bin:$PATH" script -qec "$T/app/bin/mobro" /dev/null </dev/null >/dev/null
fi
has chat manual
has chat --strict-mcp-config
grep -q '「someone」' "$CALLS/chat.args" || fail "チャットに所有者が伝わらない"
secret chat ''
jq -e '.permissions | (.ask | index("Bash(bin/mobro publish *)")) and (.allow | any(test("publish")) | not)' \
  "$ROOT/prompts/chat-settings.json" >/dev/null || fail "確認なしで publish できる"
echo "ok: チャット"
