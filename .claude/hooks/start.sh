#!/usr/bin/env bash
# セッションの始めに、検査の出発点を記録し、クラウドでは足りない道具を入れる。
# ここに出した文は Claude に伝わる。入れられなくても、セッションは始める。
set -euo pipefail
# shellcheck source=.claude/hooks/lib.sh
. "$(dirname "$0")/lib.sh"

# 記録が無ければ、今の状態を検査済みとみなす。質問に答えただけで検査が走らないようにする。
[ -e .build/hook/checked ] || fingerprint >.build/hook/checked

[ "${CLAUDE_CODE_REMOTE:-}" = true ] || exit 0

# flake.lock の nixpkgs と同じ版にする。上げるときは、ハッシュ値も直す。
version=0.11.0
sha256=8c3be12b05d5c177a04c29e3c78ce89ac86f1595681cab149b65b97c4e227198

install_shellcheck() {
  local archive=.build/hook/shellcheck.tar.xz
  curl -fsSL --retry 2 --max-time 30 -o "$archive" \
    "https://github.com/koalaman/shellcheck/releases/download/v$version/shellcheck-v$version.linux.x86_64.tar.xz" \
    && echo "$sha256  $archive" | sha256sum --check --status \
    && mkdir -p .build/tools \
    && tar -xJf "$archive" -C .build/tools --strip-components=1 "shellcheck-v$version/shellcheck"
}

if ! shellcheck --version 2>/dev/null | grep -qxF "version: $version"; then
  install_shellcheck || { echo "shellcheck $version を入れられませんでした。shellcheck の検査は CI で確かめてください。"; exit 0; }
fi
[ -z "${CLAUDE_ENV_FILE:-}" ] || echo "export PATH=\"$PWD/.build/tools:\$PATH\"" >>"$CLAUDE_ENV_FILE"
