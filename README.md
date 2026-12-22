# mobro

GitHub の issue 1 件を Claude Code に実装させ、検査を通ったパッチを PR にする。
工程ごとに使い捨てのコンテナを分け、GitHub のトークンを Claude に渡さない。

## 使い方

ホストに要るのは bash、docker、jq。

```sh
cp .env.example .env   # 値を入れる。コミットしない
bin/mobro build
bin/mobro run etoki 123 --dry-run   # パッチの検査まで。push も PR 作成もしない
bin/mobro run etoki 123             # PR まで作る
```

## 工程

`fetch` → `setup` → `implement` → `patch` → `verify` → `publish`

`--dry-run` は `verify` で止まる。工程ごとの権限は
[ADR 0002](docs/adr/0002-separate-privileges-by-stage.md) にある。

対象リポジトリには `make setup` と `make test lint` があるものとする
（[ADR 0003](docs/adr/0003-target-contract.md)）。`.env` で変えられる。

## 実行の記録

`runs/<実行ID>/` に残る。

| 場所                 | 中身                                   |
| -------------------- | -------------------------------------- |
| `logs/<工程>.log`    | 工程の出力                             |
| `timings.tsv`        | 工程、終了コード、秒数                 |
| `patch/change.patch` | 元のコミットとの差                     |
| `claude/`            | Claude の全イベントと最後のまとめ      |
| `input/`             | 元の clone と issue                    |
| `tree/`、`check/`    | 実装した作業ツリー、検査した作業ツリー |

道具と依存は、対象ごとの docker ボリューム `mobro-nix-*` と `mobro-home-*` に残る。

## テスト

`tests/run.sh` は docker を代役に差し替え、秘密を渡す工程と制限の掛け方、
パッチの受け渡しを確かめる。本物の Docker と Claude は使わない。
