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
[ "$1" = run ] || exit 0
stage=$(basename "${!#}" .sh)
printf '%s\n' "$@" >"$CALLS/$stage.args"
env | grep -o '^[A-Z_]*=.*SECRET.*' >"$CALLS/$stage.env" || true
[ "${FAIL_STAGE:-}" != "$stage" ] || exit 7
D
chmod +x "$T/bin/docker"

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
