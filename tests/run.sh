#!/usr/bin/env bash
# docker を代役に差し替えた試験。権限の分け方（ADR 0002）が崩れたら落ちる。
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/app" "$T/bin"
cp -R "$ROOT/bin" "$ROOT/cmd" "$ROOT/go.mod" "$ROOT/flake.lock" "$ROOT/stages" "$ROOT/prompts" "$T/app/"
fail() { echo "FAIL: $*" >&2; exit 1; }
# flake の環境では、この名前が環境変数になっている。大きな出力を入れると Linux の上限を超え、
# どのコマンドも起動できなくなるので、外しておく。
unset out name
# 環境の外でも動く所（go が無いときの案内と、開発用のフック）は、Mac では標準の bash 3.2 で試す（ADR 0009）。
outer_bash=$(command -v bash)
[ "$(uname)" != Darwin ] || outer_bash=/bin/bash

# 代役は、呼ばれるたびに、渡してはいけないものが無いかを調べて $LEAKS に書く。no_leaks で落とす。
# 手元の本物の鍵を画面に出さないよう、書くのは種類と場所だけにし、値は書かない。
cat >"$T/audit.sh" <<'D'
# shellcheck shell=bash
leak() { echo "$1" >>"$LEAKS"; }
audit_args() { # <相手> <引数...>
  local who=$1 a
  shift
  for a in "$@"; do
    case $a in
      *SECRET*) leak "$who の引数に鍵がある" ;;
      *.env | *.env[:,]*) leak "$who の引数に .env がある" ;;
    esac
  done
}
audit_env() { ! env | grep -q SECRET- || leak "$1 の環境に鍵がある"; }
# docker run に渡してよい引数と、見せてよい場所は、ここに挙げたものだけ（ADR 0002）。
audit_run() { # <工程> run <引数...>
  local stage=$1 from
  shift 2
  while :; do
    case $1 in
      --rm | --init) shift ;;
      --name | --user | --cap-drop | --pids-limit | -e) shift 2 ;;
      --network | --security-opt)
        case $2 in none | no-new-privileges) ;; *) leak "$stage の制限を緩めている: $1 $2" ;; esac
        shift 2 ;;
      -v)
        from=${2%%:*}
        case $from in
          *..*) leak "$stage に見せてはいけない場所: $from" ;;
          "$APP/stages" | "$APP/prompts" | "$APP"/runs/*/?* | mobro-nix-* | mobro-home-*) ;;
          *) leak "$stage に見せてはいけない場所: $from" ;;
        esac
        shift 2 ;;
      -*) leak "$stage に決めていない引数がある: ${1%%=*}"; return ;;
      *) return ;; # イメージの名前。この後は、コンテナの中の命令
    esac
  done
}
D

# 代役: 引数と、-e で名指しされた環境変数だけを、工程ごとに控える。
cat >"$T/bin/docker" <<'D'
#!/usr/bin/env bash
. "$AUDIT"
[ "$1" = run ] || { audit_args "docker $1" "$@"; audit_env "docker $1"; }
if [ "$1" = info ] && [ -n "${DOCKER_DOWN:-}" ]; then exit 1; fi
[ "$1" = run ] || exit 0
stage=$(basename "${!#}" .sh)
for a in "$@"; do [ "$a" != TRY=1 ] || stage=try; done # inspect が案を試すとき
printf '%s\n' "$@" >"$CALLS/$stage.args"
audit_args "$stage" "$@"
audit_run "$stage" "$@"
# 手元の本物の鍵を拾って画面に出さないよう、試験用の値だけを控える。変数の名前、前置き、
# 改行は問わないが、base64 などで形を変えた鍵は見つけられない。
env | grep -E 'SECRET-(claude|read|write|host)' >"$CALLS/$stage.env" || true
echo "RAW-$stage"
echo "警告: from-$stage"
[ "$stage" != publish ] || echo "${PR_URL-https://github.com/someone/thing/pull/34}"
for a in "$@"; do
  case $stage:$a in
    inspect:*:/out) echo "${PLAN-$DEFAULT_PLAN}" >"${a%:/out}/plan.json" ;;
    leftovers:*:/out) echo "{\"generated\":[\"node_modules/\"],\"rewritten\":[$REWRITTEN]}" >"${a%:/out}/leftovers.json" ;;
    *:/out) echo '{"type":"result","is_error":false,"permission_denials":[{"tool_name":"Bash","tool_input":{"command":"go test\u001b[2J ./..."}}]}' >"${a%:/out}/events.jsonl" ;;
  esac
done
if [ "$stage" = implement ]; then
  printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"直す\u001b[2J"},{"type":"tool_use","name":"Edit","input":{"file_path":"/tree/a.go"}}]}}'
fi
sleep "${STAGE_SLEEP:-0}"
# 案を試している間に、利用者が要望を付けて調べ直す。
if [ "$stage" = try ] && [ -n "${PLAN_DURING_TRY:-}" ]; then
  mkdir "$CALLS/during"
  PLAN=$PLAN_DURING_TRY PLAN_DURING_TRY='' CALLS=$CALLS/during "$APP/bin/mobro" inspect thing 'lint を外して' >"$CALLS/during/out" 2>&1 || exit 8
fi
[ "${FAIL_STAGE:-}" != "$stage" ] || exit 7
D
cat >"$T/bin/colima" <<'D'
#!/usr/bin/env bash
. "$AUDIT"
audit_args colima "$@"
audit_env colima
printf '%s\n' "$@" >"$CALLS/colima.args"
D
chmod +x "$T/bin/docker" "$T/bin/colima"

cat >"$T/app/.env" <<'D'
ANTHROPIC_API_KEY=SECRET-claude
MOBRO_GITHUB_READ_TOKEN=SECRET-read
MOBRO_GITHUB_WRITE_TOKEN=SECRET-write
MOBRO_OWNER=someone
D

# 手元のシェルにある鍵が、どの工程にもチャットにも渡らないことを確かめる。
# .env の鍵と取り違えても気づけるよう、別の値にする。
export ANTHROPIC_API_KEY=SECRET-host CLAUDE_CODE_OAUTH_TOKEN=SECRET-host
export MOBRO_GITHUB_READ_TOKEN=SECRET-host MOBRO_GITHUB_WRITE_TOKEN=SECRET-host
export GH_TOKEN=SECRET-host GITHUB_TOKEN=SECRET-host

# フックの中や、クラウドの Claude Code から動かしても、結果が変わらないようにする。
unset MOBRO_SESSION CLAUDE_CODE_REMOTE CLAUDE_ENV_FILE

APP=$(cd "$T/app" && pwd -P)
export APP AUDIT=$T/audit.sh LEAKS=$T/leaks
export CALLS=$T/calls REWRITTEN=''
export DEFAULT_PLAN='{"tools":["nodejs_22","uv"],"setup":"npm ci","verify":"npm test && npm run lint","notes":"画面の検査は外した"}'
mobro() { # 画面に出たものは、最後に鍵を探せるよう $T/screen にも残す
  local rc=0
  rm -rf "$CALLS"
  mkdir "$CALLS"
  PATH="$T/bin:$PATH" "$T/app/bin/mobro" "$@" >"$T/stdout" 2>"$T/stderr" || rc=$?
  cat "$T/stdout" "$T/stderr" >>"$T/screen"
  cat "$T/stdout"
  cat "$T/stderr" >&2
  return "$rc"
}
no_leaks() {
  [ ! -s "$LEAKS" ] || fail "渡してはいけないものを渡した: $(sort -u "$LEAKS")"
  ! grep -rq SECRET "$T/screen" "$T"/same-*/out "$T/app/runs" "$T/app/repos" 2>/dev/null || fail "画面か記録に鍵が残った"
}
has() { grep -qxF -- "$2" "$CALLS/$1.args" || fail "$1 に $2 がない"; }
# コンテナの制限が掛かっていて、引数に秘密が載っていないこと。
confined() {
  has "$1" --cap-drop
  has "$1" ALL
  has "$1" no-new-privileges
  has "$1" REPO=someone/thing
  ! grep -q -e docker.sock -e privileged -e SECRET "$CALLS/$1.args" || fail "$1 の引数に渡してはいけないものがある"
}
secret() { [ "$(cat "$CALLS/$1.env")" = "$2" ] || fail "$1 に渡った秘密が違う: $(cat "$CALLS/$1.env")"; }
run_id() { sed -n 's|^ログ: .*/runs/\(.*\)/logs$|\1|p' <<<"$1"; }

saved=$T/app/repos/someone/thing.json
out=$(mobro run thing 12)
for s in preflight-claude preflight-write fetch inspect try leftovers setup implement patch verify check-issue publish; do
  confined "$s"
done
secret preflight-claude ANTHROPIC_API_KEY=SECRET-claude
secret preflight-write GH_TOKEN=SECRET-write
secret fetch GH_TOKEN=SECRET-read
secret inspect ANTHROPIC_API_KEY=SECRET-claude
secret try ''
secret leftovers ''
secret setup ''
secret implement ANTHROPIC_API_KEY=SECRET-claude
secret patch ''
secret verify ''
secret check-issue GH_TOKEN=SECRET-read
secret publish GH_TOKEN=SECRET-write
has patch none
has leftovers none
! grep -rqE 'dangerously|bypassPermissions' "$ROOT/bin" "$ROOT/cmd" "$ROOT/stages" || fail "権限確認を飛ばしている"
no_leaks
echo "ok: 秘密と制限"

# issue は外から来た文なので、動かす命令を決める工程には見せない。
[ "$(grep -E ':/(input|src)' "$CALLS/inspect.args" | sed 's/.*:\(.*:.*\)/\1/')" = /src:ro ] || fail "inspect に issue が見える"
grep -q '/input/src:/src:ro$' "$CALLS/inspect.args" || fail "inspect に対象のコードだけを渡していない"
rev=$(jq -r .nodes.nixpkgs.locked.rev "$ROOT/flake.lock")
for s in try setup implement verify; do
  has "$s" 'SETUP_CMD=npm ci'
  has "$s" 'VERIFY_CMD=npm test && npm run lint'
  has "$s" 'TOOLS=nodejs_22 uv'
  has "$s" "NIXPKGS=github:NixOS/nixpkgs/$rev"
done
has publish 'VERIFY_CMD=npm test && npm run lint'
has publish 'PLAN_NOTES=画面の検査は外した'
has implement MOBRO_SESSION=1
grep -qxF '      検査: npm test && npm run lint' <<<"$out" || fail "決めた検査が画面に出ない"
jq -e '.verify == "npm test && npm run lint" and .generated == ["node_modules/"]' "$saved" >/dev/null || fail "決めた方法が残らない"
grep -q '/plan.json:/plan.json:ro$' "$CALLS/patch.args" || fail "命令が作るものが patch に伝わらない"
out=$(mobro run thing 12 --dry-run)
[ ! -e "$CALLS/inspect.args" ] && [ ! -e "$CALLS/try.args" ] || fail "決まっているのに調べ直した"
grep -qxF '検査: npm test && npm run lint' <<<"$out" || fail "使う検査が画面に出ない"
before=$(cat "$saved")
if FAIL_STAGE=try mobro inspect thing 'lint を外して' >/dev/null 2>&1; then fail "通らない方法を決めた"; fi
[ "$(cat "$saved")" = "$before" ] || fail "通らなかったのに、前の方法を消した"
grep -qF 'lint を外して' "$T"/app/runs/*-thing-inspect-*/inspect/history.md || fail "要望が伝わらない"
grep -qx RAW-try "$T"/app/runs/*-thing-inspect-*/inspect/history.md || fail "通らなかった理由が、次の案に伝わらない"
[ ! -e "$CALLS/setup.args" ] || fail "inspect が実装まで進んだ"
PLAN='{"tools":[],"setup":"","verify":"npm test","notes":""}' mobro inspect thing 'lint を外して' >/dev/null
jq -e '.verify == "npm test"' "$saved" >/dev/null || fail "要望に合わせた方法が残らない"
out=$(REWRITTEN='"go.sum"' mobro inspect thing)
id=$(run_id "$out")
grep -qF 'go.sum' "$T/app/runs/$id/inspect/history.md" || fail "書き換えたことが、次の案に伝わらない"
jq -e '.notes | test("go.sum")' "$saved" >/dev/null || fail "書き換えを避けられないことを残さない"
for bad in '{"tools":["x ]; y"],"setup":"","verify":"a","notes":""}' '{"tools":[],"setup":"","verify":"a\nb","notes":""}'; do
  if PLAN=$bad mobro inspect thing >/dev/null 2>&1; then fail "使えない方法を受け取った: $bad"; fi
  [ ! -e "$CALLS/try.args" ] || fail "使えない方法を試した: $bad"
done
rm "$saved"
out=$(FAIL_STAGE=try mobro run thing 12 --dry-run)
has verify VERIFY_CMD=
grep -qF '検査: なし' <<<"$out" || fail "検査が無いことを伝えない"
[ ! -e "$saved" ] || fail "決まらなかった方法を残した"
# run が調べている間に利用者が決め直した方法を、run が黙って上書きしない。
out=$(PLAN_DURING_TRY='{"tools":[],"setup":"","verify":"npm test","notes":""}' mobro run thing 12 --dry-run)
jq -e '.verify == "npm test"' "$saved" >/dev/null || fail "利用者が決め直した方法を、run が上書きした"
has verify 'VERIFY_CMD=npm test && npm run lint'
grep -qF '別の方法が残された' <<<"$out" || fail "決めた方法を残さなかったことを伝えない"
[ "$(ls -A "$(dirname "$saved")")" = thing.json ] || fail "書きかけのファイルが残った"
rm "$saved"
echo 'MOBRO_VERIFY_CMD=true' >>"$T/app/.env"
if mobro run thing 12 --dry-run >/dev/null 2>&1; then fail "使わなくなった設定を黙って無視した"; fi
sed -i.bak '/^MOBRO_VERIFY_CMD/d' "$T/app/.env"
echo "ok: 準備と検査の方法"

mobro run thing 12 --dry-run >/dev/null
[ -e "$CALLS/verify.args" ] && [ ! -e "$CALLS/publish.args" ] || fail "dry-run が publish を呼んだ"
[ -e "$CALLS/preflight-claude.args" ] || fail "dry-run が Claude の鍵を確かめない"
[ ! -e "$CALLS/preflight-write.args" ] || fail "dry-run が書き込みトークンを使った"
echo "ok: dry-run"

if FAIL_STAGE=setup mobro run thing 12 --dry-run >/dev/null 2>&1; then fail "失敗した工程を見逃した"; fi
[ ! -e "$CALLS/implement.args" ] || fail "失敗のあとに進んだ"
echo "ok: 失敗で止まる"

# 同じ issue を同時に始めても、実行ID が重ならず、どれも最後まで進む。
pids=()
for i in 1 2 3 4; do
  mkdir "$T/same-$i"
  CALLS=$T/same-$i PATH="$T/bin:$PATH" "$T/app/bin/mobro" run thing 12 --dry-run >"$T/same-$i/out" 2>&1 &
  pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid" || fail "同時に始めた実行が失敗した: $(cat "$T"/same-*/out)"; done
[ "$(for i in 1 2 3 4; do run_id "$(cat "$T/same-$i/out")"; done | sort -u | wc -l)" -eq 4 ] || fail "同時に始めた実行の記録が分かれない"
echo "ok: 同時に始める"

MOBRO_COLIMA_PROFILE=x HOME=$(cd "$T" && pwd -P) mobro build >/dev/null
[ ! -e "$CALLS/colima.args" ] || fail "docker に繋がるのに VM を起動した"
DOCKER_DOWN=1 MOBRO_COLIMA_PROFILE=x HOME=$(cd "$T" && pwd -P) mobro build >/dev/null
has colima x
has colima --activate=false
if DOCKER_DOWN=1 MOBRO_COLIMA_PROFILE='' mobro build >/dev/null 2>&1; then fail "docker に繋がらないのに進んだ"; fi
[ ! -e "$CALLS/colima.args" ] || fail "flake の環境の外で VM を起動した"
echo "ok: VM の起動"

out=$(mobro run thing 12 --dry-run)
! grep -q -e RAW- -e '"type"' -e $'\033' <<<"$out" || fail "生のログか制御文字が画面に出た"
grep -qF 'Claude: 直す' <<<"$out" || fail "Claude の発言が画面に出ない"
grep -qxF '    - Edit a.go' <<<"$out" || fail "Claude の使った道具が画面に出ない"
grep -qxF '    警告: from-fetch' <<<"$out" || fail "警告が画面に出ない"
! grep -q -e from-inspect -e from-setup -e from-verify <<<"$out" || fail "対象のコードの出力を警告として出した"
grep -qF -- '- Bash go test' <<<"$out" || fail "断られた操作が画面に出ない"
grep -qx RAW-setup "$T"/app/runs/*/logs/setup.log || fail "ログがファイルに残っていない"
out=$(mobro run thing 12 --dry-run --verbose)
grep -qx RAW-setup <<<"$out" || fail "--verbose で生のログが出ない"
for s in setup implement; do
  if out=$(FAIL_STAGE=$s mobro run thing 12 --dry-run 2>&1); then fail "$s の失敗を見逃した"; fi
  grep -qx "RAW-$s" <<<"$out" || fail "$s が失敗したのにログの最後が出ない"
done
echo "ok: 画面の出力"

for s in preflight-claude preflight-write; do
  if FAIL_STAGE=$s mobro run thing 12 >/dev/null 2>&1; then fail "$s の失敗を見逃した"; fi
  [ ! -e "$CALLS/fetch.args" ] || fail "$s が失敗したのに進んだ"
  [ -e "$CALLS/preflight-write.args" ] || fail "$s が失敗して残りを確かめなかった"
done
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
if out=$(FAIL_STAGE=verify mobro run thing 12 --dry-run 2>&1); then fail "verify の失敗を見逃した"; fi
id=$(run_id "$out")
[ -n "$id" ] || fail "ログの場所が出ない"
if mobro publish "$id" >/dev/null 2>&1; then fail "検査を通っていない実行を PR にした"; fi
if mobro publish ../x >/dev/null 2>&1; then fail "実行ID でないものを受け取った"; fi
echo "ok: 権限の確認と publish のやり直し"

ISSUE_JSON='{"number":12,"repository_url":"https://api.github.com/repos/someone/thing"}'
out=$(mobro run thing 12 --dry-run)
parent=$(run_id "$out")
echo "$ISSUE_JSON" >"$T/app/runs/$parent/input/issue.json"
if mobro continue "$parent" 直して >/dev/null 2>&1; then fail "会話の無い実行を続けた"; fi
sid=0123abcd-0000-4000-8000-0123456789ab
echo '{"type":"result","session_id":"'$sid'"}' >>"$T/app/runs/$parent/claude/events.jsonl"
echo '{}' >"$T/app/runs/$parent/claude/session.jsonl"
if mobro continue "$parent" ' ' >/dev/null 2>&1; then fail "空の依頼で続けた"; fi
# shellcheck disable=SC2016
request='ここを $(id) 直して' # 展開されずに届くことを見る
out=$(mobro continue "$parent" "$request")
child=$(run_id "$out")
[ -n "$child" ] && [ "$child" != "$parent" ] || fail "続きが新しい実行にならない"
[ "$(cat "$T/app/runs/$child/request/request.md")" = "$request" ] || fail "依頼がそのまま残らない"
[ "$(cat "$T/app/runs/$child/parent")" = "$parent" ] || fail "前の実行が分からない"
[ "$(cat "$T/app/runs/$child/input/issue.json")" = "$ISSUE_JSON" ] || fail "issue が引き継がれない"
P=$(cd "$T/app" && pwd -P)/runs/$parent
has setup "$P/patch:/parent/patch:ro"
has implement "$P/claude:/parent/claude:ro"
has implement "RESUME_ID=$sid"
secret implement ANTHROPIC_API_KEY=SECRET-claude
secret setup ''
secret check-issue GH_TOKEN=SECRET-read
[ ! -e "$CALLS/fetch.args" ] && [ ! -e "$CALLS/publish.args" ] && [ ! -e "$CALLS/preflight-write.args" ] || fail "続きが fetch か書き込みをした"
! grep -q '^PR_' "$CALLS/implement.args" || fail "PR の無い続きに PR を伝えた"
echo "ok: 続きから直す"

mobro publish "$child" >/dev/null
! grep -q '^PR_' "$CALLS/publish.args" || fail "新しい PR なのに、足す先を伝えた"
branch=mobro/issue-12-$child
keep_session() { # 本物の Claude が残す記録の代わり
  echo "$ISSUE_JSON" >"$T/app/runs/$1/input/issue.json"
  echo '{"type":"result","session_id":"'$sid'"}' >>"$T/app/runs/$1/claude/events.jsonl"
  echo '{}' >"$T/app/runs/$1/claude/session.jsonl"
}
keep_session "$child"
fix=$(run_id "$(mobro continue "$child" 直して)")
[ -n "$fix" ] || fail "PR にした実行を続けられない"
for s in check-issue fetch implement; do
  has "$s" PR_NUMBER=34
  has "$s" "PR_BRANCH=$branch"
done
secret fetch GH_TOKEN=SECRET-read
! grep -q /parent/patch "$CALLS/setup.args" || fail "PR に入っている変更を、もう一度当てようとした"
[ ! -e "$CALLS/publish.args" ] && [ ! -e "$CALLS/preflight-write.args" ] || fail "PR の続きが書き込みをした"
keep_session "$fix"
fix2=$(run_id "$(mobro continue "$fix" 直して)")
[ ! -e "$CALLS/fetch.args" ] || fail "PR に足す前の続きが、変更を捨てて取り直した"
has setup "$(cd "$T/app" && pwd -P)/runs/$fix/patch:/parent/patch:ro"
echo "$ISSUE_JSON" >"$T/app/runs/$fix2/input/issue.json"
out=$(mobro publish "$fix2")
grep -qF 'PR #34' <<<"$out" || fail "足す先の PR が画面に出ない"
has check-issue PR_NUMBER=34
has publish "PR_BRANCH=$branch"
secret publish GH_TOKEN=SECRET-write
if mobro publish "$fix2" >/dev/null 2>&1; then fail "同じ修正を 2 回足した"; fi
keep_session "$fix2"
mobro continue "$fix2" 直して >/dev/null
has fetch "PR_BRANCH=$branch"
echo '{"number":34,"branch":"main"}' >"$T/app/runs/$fix2/pr.json"
if mobro continue "$fix2" 直して >/dev/null 2>&1; then fail "mobro のものでないブランチを足す先にした"; fi
rm "$T/app/runs/$fix2/pr.json"
if mobro continue "$fix2" 直して >/dev/null 2>&1; then fail "PR の分からない実行を続けた"; fi
echo "ok: PR の続きから直す"

# 取得を終えた実行を、GitHub の鍵なしで検査まで進める。
fetched() { # 取得だけを終えた実行を作り、その実行ID を出す
  local out
  rm -f "$saved"
  if out=$(FAIL_STAGE=fetch mobro run thing 12 2>&1); then fail "fetch の失敗を見逃した"; fi
  out=$(run_id "$out")
  printf 'fetch\t0\t1\n' >>"$T/app/runs/$out/timings.tsv"
  echo "$ISSUE_JSON" >"$T/app/runs/$out/input/issue.json"
  echo "$out"
}
only_claude_key() {
  [ "$(cat "$CALLS"/*.env | sort -u)" = ANTHROPIC_API_KEY=SECRET-claude ] || fail "work が Claude のほかの鍵を渡した"
  for s in fetch publish preflight-write check-issue; do
    [ ! -e "$CALLS/$s.args" ] || fail "work が $s を動かした"
  done
}
refuses() { # <実行ID> <理由>
  if out=$(mobro work "$1" 2>&1); then fail "進めてはいけない実行を進めた: $2"; fi
  grep -qF "$2" <<<"$out" || fail "進めない理由が違う: $out"
  [ -z "$(ls "$CALLS")" ] || fail "断ったのに、工程を動かした: $2"
}
plan_with() { echo '{"tools":[],"setup":"","verify":"'"$1"'","notes":""}'; }
id=$(fetched)
cp "$T/app/.env" "$T/env"
sed -i.bak '/^MOBRO_GITHUB_/d' "$T/app/.env"
mobro work "$id" >/dev/null || fail "GitHub の鍵が無いと進まない: $(cat "$T/stderr")"
cp "$T/env" "$T/app/.env"
only_claude_key
[ -e "$CALLS/inspect.args" ] || fail "方法が決まっていないのに調べない"
has verify 'VERIFY_CMD=npm test && npm run lint'
mobro publish "$id" >/dev/null || fail "work で検査を通った実行を PR にできない"
# 方法は、実行に残したもの、対象ごとに残したものの順に使う。
id=$(fetched)
plan_with 'npm run own' >"$T/app/runs/$id/plan.json"
plan_with 'npm run later' >"$saved"
out=$(mobro work "$id")
only_claude_key # .env に GitHub の鍵があっても渡さない
[ ! -e "$CALLS/inspect.args" ] || fail "方法が決まっているのに調べた"
has verify 'VERIFY_CMD=npm run own'
grep -qF "mobro publish $id" <<<"$out" || fail "PR にする方法を案内しない"
id=$(fetched)
plan_with 'npm run saved' >"$saved"
mobro work "$id" >/dev/null
[ ! -e "$CALLS/inspect.args" ] || fail "対象の方法が決まっているのに調べた"
has verify 'VERIFY_CMD=npm run saved'
jq -e '.verify == "npm run saved"' "$T/app/runs/$id/plan.json" >/dev/null || fail "使った方法が実行に残らない"
# 途中で落ちた工程は、ログだけが残る。
for s in inspect setup; do
  id=$(fetched)
  : >"$T/app/runs/$id/logs/$s.log"
  refuses "$id" もう始めた実行
done
id=$(fetched)
printf 'fetch\t7\t1\n' >"$T/app/runs/$id/timings.tsv"
refuses "$id" 取得が終わっていない
id=$(fetched)
echo "$parent" >"$T/app/runs/$id/parent"
refuses "$id" 続きから直す実行
echo "ok: 取得したところから進める"

mkdir "$T/nogo"
ln -s "$outer_bash" "$T/nogo/bash"
ln -s "$(command -v dirname)" "$T/nogo/dirname"
if out=$(PATH=$T/nogo "$T/app/bin/mobro" 2>&1); then fail "go が無いのに進んだ"; fi
grep -qF 'go が見つかりません' <<<"$out" || fail "go が無いときに、環境への入り方を案内しない: $out"
echo "ok: go が無いときの案内"

# docker の代役は工程の中身を動かさないので、置き場所だけを差し替えた patch.sh を直接動かす。
# 引数は、作業ツリーに加える変更。
patch_stage() {
  local p=$T/patch-stage
  rm -rf "$p"
  mkdir -p "$p/tmp" "$p/patch" "$p/input/src/.github/workflows"
  sed -E "s#/(tmp|tree|input|patch|plan\.json)#$p&#g" "$ROOT/stages/patch.sh" >"$p/patch.sh"
  echo '{}' >"$p/plan.json"
  (
    export GIT_CONFIG_GLOBAL=/dev/null # 手元の git の設定に左右されないようにする
    cd "$p/input/src"
    printf 'on: push\njobs: {}\n' >.github/workflows/ci.yml
    git init --quiet -b main
    git add -A
    git -c user.name=test -c user.email=test@localhost commit --quiet -m 元
    git clone --quiet . "$p/tree"
    cd "$p/tree"
    echo 変更 >a.txt
    eval "$1"
    bash "$p/patch.sh"
  )
}
warns() {
  out=$(patch_stage "$2") || fail "$1: patch が失敗した"
  grep -q '^警告: .*Workflows' <<<"$out" || fail "$1: CI の定義を変えた警告が出ない"
}
ci='echo "# 変更" >>.github/workflows/ci.yml'
warns 変更 "$ci"
# 一覧がパイプに収まらない量（64 KiB より多い）にする。
name=$(printf '%0150d' 0)
warns 変更が多い "$ci; seq 2000 | sed 's/^/$name/' | xargs touch"
warns 日本語の名前 'echo "on: push" >.github/workflows/検査.yml'
warns 移動 'mv .github/workflows/ci.yml ci.yml'
warns 削除 'rm .github/workflows/ci.yml'
out=$(patch_stage 'mkdir -p docs/.github/workflows; echo x >docs/.github/workflows/ci.yml; echo x >.github/CODEOWNERS') \
  || fail "CI の定義を変えない patch が失敗した"
! grep -q '^警告: ' <<<"$out" || fail "CI の定義を変えていないのに警告が出た"
echo "ok: CI の定義を変えた警告"

echo 'MOBRO_OWNER=github_pat_SECRET' >>"$T/app/.env"
if out=$(mobro run thing 12 2>&1); then fail "MOBRO_OWNER の誤りを見逃した"; fi
! grep -q SECRET <<<"$out" || fail "MOBRO_OWNER の値が画面に出た"
echo "ok: 鍵を画面に出さない"

sed -i.bak '/^MOBRO_OWNER=github_pat/d' "$T/app/.env"
mobro issues thing >/dev/null
has issues REPO=someone/thing
secret issues GH_TOKEN=SECRET-read

before=$(echo "$T"/app/runs/*)
mobro check thing >/dev/null || fail "権限があるのに check が失敗した"
[ "$(cd "$CALLS" && echo *.args)" = preflight-write.args ] || fail "check がほかの工程を動かした"
confined preflight-write
secret preflight-write GH_TOKEN=SECRET-write
if FAIL_STAGE=preflight-write mobro check thing >/dev/null 2>&1; then fail "check が権限の不足を見逃した"; fi
[ "$(echo "$T"/app/runs/*)" = "$before" ] || fail "check が runs/ に記録を残した"
sed -i.bak '/^MOBRO_GITHUB_WRITE_TOKEN=/d' "$T/app/.env"
if out=$(mobro check thing 2>&1); then fail "check が書き込みトークンの無いことを見逃した"; fi
grep -qF MOBRO_GITHUB_WRITE_TOKEN <<<"$out" || fail "check が足りないトークンの名前を出さない"
[ ! -e "$CALLS/preflight-write.args" ] || fail "check が書き込みトークンの無いまま進んだ"
mv "$T/app/.env.bak" "$T/app/.env"
echo "ok: PR を作る権限だけを確かめる"

# docker の代役は工程の中身を動かさない。GitHub の誤りの伝え方は、gh と git を代役にして
# 工程を直接動かし、確かめる。
mkdir "$T/github" "$T/stages"
for s in lib issues fetch; do
  sed -e "s|/tmp/|$T/|g" -e "s|/input/|$T/|g" -e "s|/mobro/stages|$T/stages|" "$ROOT/stages/$s.sh" >"$T/stages/$s.sh"
done
cat >"$T/github/gh" <<'D'
#!/usr/bin/env bash
for a in "$@"; do case $a in repos/*) path=$a ;; esac; done
case $path in
  repos/someone/thing) echo '{}'; exit 0 ;;
  repos/someone/thing/issues/12) echo '{"number":12,"title":"直す","state":"open","html_url":"URL","body":"本文"}'; exit 0 ;;
  repos/someone/thing/issues\?*) echo '#12 直す'; exit 0 ;;
  repos/someone/denied*) echo '{}'; echo 'gh: Forbidden (HTTP 403)' >&2; exit 1 ;;
esac
echo '{"message":"Not Found"}'
echo 'gh: Not Found (HTTP 404)' >&2
exit 1
D
printf '%s\n' '#!/usr/bin/env bash' 'exit 128' >"$T/github/git"
chmod +x "$T/github/gh" "$T/github/git"
direct() { PATH="$T/github:$PATH" REPO=someone/$2 ISSUE=$3 bash "$T/stages/$1.sh" 2>&1; }
direct issues thing 12 | grep -qF '#12 直す（open）' || fail "issue の本文が出ない"
[ "$(direct issues thing '')" = '#12 直す' ] || fail "issue の一覧が出ない"
if out=$(direct issues thing 99); then fail "無い番号を見逃した"; fi
grep -qF '番号を確かめてください' <<<"$out" || fail "無い番号だと伝わらない"
! grep -qF 'Repository access' <<<"$out" || fail "無い番号なのに、トークンを直させる"
for n in 12 ''; do
  if out=$(direct issues hidden "$n"); then fail "見えないリポジトリを見逃した"; fi
  grep -qF 'someone/hidden が見えません' <<<"$out" || fail "見えないリポジトリだと伝わらない"
  grep -qF 'Only select repositories' <<<"$out" || fail "見えないリポジトリの直し方が出ない"
  ! grep -q -e '番号' -e message <<<"$out" || fail "見えないリポジトリなのに、番号か GitHub の生の応答を出した"
done
if out=$(direct issues denied 12); then fail "読めない issue を見逃した"; fi
grep -qF 'Issues が Read-only か' <<<"$out" || fail "issue を読む権限の直し方が出ない"
if out=$(direct fetch hidden 12); then fail "clone の失敗を見逃した"; fi
grep -qF 'Only select repositories' <<<"$out" || fail "clone できないときの直し方が出ない"
echo "ok: 読めない理由を伝え分ける"

cat >"$T/bin/claude" <<'D'
#!/usr/bin/env bash
. "$AUDIT"
audit_args チャット "$@"
printf '%s\n' "$@" >"$CALLS/chat.args"
# docker の代役と同じ書き方で、試験用の値だけを控える。
env | grep -E 'SECRET-(claude|read|write|host)' >"$CALLS/chat.env" || true
echo "${MOBRO_SESSION:-}" >"$CALLS/chat.session"
D
chmod +x "$T/bin/claude"
if mobro </dev/null >/dev/null 2>&1; then fail "端末でないのにチャットを開いた"; fi
# 端末が要るので、script で疑似端末を作る。引数の形が macOS と Linux で違う。
rm -rf "$CALLS"; mkdir "$CALLS"
if [ "$(uname)" = Darwin ]; then
  PATH="$T/bin:$PATH" script -q /dev/null "$T/app/bin/mobro" </dev/null >>"$T/screen"
else
  PATH="$T/bin:$PATH" script -qec "$T/app/bin/mobro" /dev/null </dev/null >>"$T/screen"
fi
has chat manual
has chat --strict-mcp-config
grep -q '「someone」' "$CALLS/chat.args" || fail "チャットに所有者が伝わらない"
secret chat ''
[ "$(cat "$CALLS/chat.session")" = 1 ] || fail "チャットで開発用のフックが動く"
for c in publish inspect; do
  jq -e --arg c "$c" '.permissions | (.ask | index("Bash(bin/mobro \($c) *)")) and (.allow | any(test($c)) | not)' \
    "$ROOT/prompts/chat-settings.json" >/dev/null || fail "確認なしで $c できる"
done
jq -e '.permissions.allow | index("Bash(bin/mobro check *)")' "$ROOT/prompts/chat-settings.json" >/dev/null \
  || fail "check に確認が要る"
echo "ok: チャット"

no_leaks
[ "$(grep -v '^#' "$ROOT/.dockerignore")" = '*' ] || fail "イメージの材料に .env が入る"
echo "ok: 最後まで鍵を渡さず、残さない"

# 開発用のフック。検査の道具を代役にし、写しの上で動かす。
H=$T/hooks
mkdir -p "$H/bin" "$H/repo/tests"
ln -s "$outer_bash" "$H/bin/bash"
cp -R "$ROOT/bin" "$ROOT/cmd" "$ROOT/go.mod" "$ROOT/flake.lock" "$ROOT/stages" "$ROOT/prompts" "$ROOT/.claude" "$H/repo/"
cat >"$H/stub" <<'D'
#!/usr/bin/env bash
name=$(basename "$0")
echo "$name" >>"$HOOK_CALLS"
echo "LOG-$name"
[ "${FAIL_CHECK:-}" != "$name" ]
D
chmod +x "$H/stub"
for p in bin/go bin/shellcheck bin/curl repo/tests/run.sh; do cp "$H/stub" "$H/$p"; done
git init --quiet "$H/repo"
export HOOK_CALLS=$H/calls
hook() { : >"$HOOK_CALLS"; PATH="$H/bin:$PATH" "$H/repo/.claude/hooks/$1.sh"; }
stop() { hook check <<<"{\"stop_hook_active\":${1:-false}}"; }
ran() { [ "$(sort -u "$HOOK_CALLS" | tr '\n' ' ')" = "$1" ] || fail "フック: $2: $(cat "$HOOK_CALLS")"; }
hook start
ran '' "手元で道具を入れようとした"
stop
ran '' "何も変えていないのに検査が動いた"
echo '// 変更' >>"$H/repo/cmd/mobro/run.go"
MOBRO_SESSION=1 stop
ran '' "mobro が開いた Claude で検査が動いた"
for s in go run.sh shellcheck; do
  if out=$(FAIL_CHECK=$s stop 2>&1); then fail "フックが $s の失敗を見逃した"; fi
  ran 'go run.sh shellcheck ' "動かない検査がある"
  grep -qx "LOG-$s" <<<"$out" || fail "落ちた $s の記録が Claude に伝わらない"
  out=$(FAIL_CHECK=$s stop true) || fail "直せない失敗で、Claude を終わらせない"
  jq -e --arg s "$s" '.systemMessage | test("落ちたまま.*" + $s)' <<<"$out" >/dev/null || fail "落ちたままの検査を利用者に知らせない"
done
stop
ran 'go run.sh shellcheck ' "落ちたあと、検査が動き直さない"
git -C "$H/repo" add -A
stop
ran '' "通ったあとに変えていないのに、検査が動いた"
rm "$H/repo/cmd/mobro/pr.go"
stop
ran 'go run.sh shellcheck ' "ファイルを消しても検査が動かない"
out=$(CLAUDE_CODE_REMOTE=true FAIL_CHECK=shellcheck hook start 2>/dev/null) || fail "道具を入れられないと、セッションが始まらない"
ran 'curl shellcheck ' "クラウドで道具を入れようとしない"
grep -qF '入れられませんでした' <<<"$out" || fail "道具を入れられないことを伝えない"
[ ! -e "$H/repo/.build/tools/shellcheck" ] || fail "中身の違う道具を入れた"
jq -e '.permissions.deny | index("Read(./.env)")' "$ROOT/.claude/settings.json" >/dev/null || fail "開発中の Claude が .env を読める"
for s in $(jq -r '.hooks[][].hooks[].command' "$ROOT/.claude/settings.json" | sed 's#.*/\(\.claude/\)#\1#'); do
  [ -x "$ROOT/$s" ] || fail "フックを動かせない: $s"
done
echo "ok: 開発用のフック"

# mobro を直すときの手順書は、mobro が開いた Claude では始まらないようにする（ADR 0010）。
for s in "$ROOT"/.claude/skills/*/SKILL.md; do
  name=$(basename "$(dirname "$s")")
  grep -qx 'disable-model-invocation: true' "$s" || fail "手順書 $name を、Claude が自分で始められる"
  jq -e --arg n "$name" '.skillOverrides[$n] == "off"' "$ROOT/prompts/chat-settings.json" >/dev/null \
    || fail "手順書 $name を、チャットで始められる"
done
echo "ok: 開発用の手順書"
