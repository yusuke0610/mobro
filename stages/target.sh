# 対象のコードを動かす工程（setup、implement、verify）で共有する。
# shellcheck shell=bash

# 取り寄せの接続が切れたまま止まることがある。既定では 5 分待つので、早めにやり直させる。
export NIX_CONFIG=$'stalled-download-timeout = 15\nconnect-timeout = 10'

# Python が作る __pycache__ を、変更に混ぜない。
export PYTHONDONTWRITEBYTECODE=1

# 対象に要る道具を足した環境で、呼んだ工程を始めからやり直す。
# mkShell を使うのは、C のコンパイラと、ライブラリの探し先も揃うため。
# nix develop は、自分が使う bash を既定の nixpkgs から別に取り寄せるので、同じ版に向ける。
if [ -n "$TOOLS" ] && [ -z "${TOOLS_READY:-}" ]; then
  export TOOLS_READY=1
  exec nix develop --override-flake nixpkgs "$NIXPKGS" --impure --expr "
    let pkgs = (builtins.getFlake \"$NIXPKGS\").legacyPackages.\${builtins.currentSystem};
    in pkgs.mkShell { packages = with pkgs; [ $TOOLS ]; }" -c bash "$0"
fi

# run は、決めた命令を見せてから動かす。空なら何もしない。2 つ目は制限時間（秒）で、0 なら限らない。
run() {
  [ -n "$1" ] || return 0
  echo "+ $1"
  local rc=0
  timeout "${2:-0}" bash -euo pipefail -c "$1" || rc=$?
  [ "$rc" -ne 124 ] || echo "制限時間（$((${2:-0} / 60)) 分）を超えました"
  return "$rc"
}
