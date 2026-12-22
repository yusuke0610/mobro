# 0002: 工程ごとに権限を分ける

- 状態: 採用

## 文脈

issue の本文と対象リポジトリのコードは、外から来た入力である。Claude がそれを
読んで動く場所に GitHub のトークンがあると、誘導されて push や漏えいに使われうる。

## 決定

| 工程      | 渡す秘密                     | 対象のコードの実行 | ネットワーク |
| --------- | ---------------------------- | ------------------ | ------------ |
| preflight | `MOBRO_GITHUB_WRITE_TOKEN`   | しない             | あり         |
| fetch     | `MOBRO_GITHUB_READ_TOKEN`    | しない             | あり         |
| setup     | なし                         | する               | あり         |
| implement | Claude の鍵                  | する               | あり         |
| patch     | なし                         | しない             | なし         |
| verify    | なし                         | する               | あり         |
| publish   | `MOBRO_GITHUB_WRITE_TOKEN`   | しない             | あり         |

- GitHub のトークンを持つ工程では、対象のコードを実行しない。
- 全工程に `--cap-drop ALL` と `no-new-privileges` を付け、root 以外で動かす。
- `docker.sock` は渡さない。
- Claude は `dontAsk` と許可リストで動かす。権限の確認を飛ばすモードは使わない。
- fetch の出力は、後の工程に読み取り専用で渡す。
- publish は Claude の作業ツリーではなく、元のコミットに `change.patch` を当てて push する。

## 残る危険

- implement は Claude の鍵を持ち、ネットワークも使える。`make` は対象のコードを
  動かすので、許可リストはこの鍵の持ち出しを防ぐ境界にはならない。
- `/nix` とホームのボリュームは、同じリポジトリの実行の間で共有する。ある回の
  implement が汚すと、verify と次の回に影響する。疑わしければボリュームを消す。
- verify が確かめるのは対象の検査が通ることだけである。検査やテスト自体を変える
  パッチもありうるので、PR は人が読む。
