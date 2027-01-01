# 0004: docker は flake で用意し、専用の VM で動かす

- 状態: 採用

## 文脈

ホストに Docker が入って起動していることを前提にすると、人によって動かない。
Docker Desktop の有無や設定の違いも結果に出る。

## 決定

- docker のクライアント、colima、jq を `flake.nix` の devShell に入れる。
- デーモンは colima の `mobro` という専用の VM で動かし、`DOCKER_HOST` で向ける。
  docker の既定の context は変えない。
- VM は cd では起動せず、`bin/mobro` が必要なときに起動する。
- `~/.docker` は使わない。
- flake の環境の外では、使う人が用意した docker をそのまま使う
  （外で動かすことは、[ADR 0009](0009-flake-as-the-only-host.md) で前提から外した）。

## 結果

- ホストに要るのは Nix と direnv になる。
- 初回は VM のイメージを取得するので時間がかかる。
- Docker Desktop など、ほかの docker にあるイメージとボリュームは見えない。
- VM に見えるのはホームの下だけなので、mobro もその下に置く。
- Intel Mac は nixpkgs が対応をやめたので、flake の対象にしない。
