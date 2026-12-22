#!/usr/bin/env bash
# docker を代役に差し替えた試験。権限の分け方（ADR 0002）が崩れたら落ちる。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/app" "$T/bin"
cp -R "$ROOT/bin" "$ROOT/stages" "$ROOT/prompts" "$T/app/"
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
for s in fetch setup implement patch verify publish; do
  has "$s" --cap-drop
  has "$s" ALL
  has "$s" no-new-privileges
  has "$s" REPO=someone/thing
  ! grep -q -e docker.sock -e privileged -e SECRET "$CALLS/$s.args" || fail "$s の引数に渡してはいけないものがある"
done
secret fetch GH_TOKEN=SECRET-read
secret setup ''
secret implement ANTHROPIC_API_KEY=SECRET-claude
secret patch ''
secret verify ''
secret publish GH_TOKEN=SECRET-write
has patch none
! grep -rqE 'dangerously|bypassPermissions' "$ROOT/bin" "$ROOT/stages" || fail "権限確認を飛ばしている"
echo "ok: 秘密と制限"

sleep 1
mobro run thing 12 --dry-run >/dev/null
[ -e "$CALLS/verify.args" ] && [ ! -e "$CALLS/publish.args" ] || fail "dry-run が publish を呼んだ"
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
