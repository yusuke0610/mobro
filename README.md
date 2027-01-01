# mobro

GitHub の issue 1 件を Claude Code に実装させ、検査を通ったパッチを PR にする。
工程ごとに使い捨てのコンテナを分け、GitHub のトークンを Claude に渡さない。

## 使い方

ホストに要るのは [Nix](https://nixos.org/download/)（flakes を有効にする）と
[direnv](https://direnv.net/)。Docker は入れなくてよい。docker、colima、Go、git は
`flake.nix` が揃え、版は `flake.lock` で固定する
（[ADR 0004](docs/adr/0004-docker-from-flake.md)）。動かすのは、いつもこの環境の中にする
（[ADR 0009](docs/adr/0009-flake-as-the-only-host.md)）。Intel Mac では使えない。

```sh
direnv allow           # 最初の 1 回だけ。direnv を使わないなら nix develop
cp .env.example .env   # 値を入れる。コミットしない
bin/mobro build
bin/mobro check etoki               # PR を作る権限があるかだけを確かめる。何も書き込まない
bin/mobro run etoki 123 --dry-run   # パッチの検査まで。push も PR 作成もしない
bin/mobro run etoki 123             # PR まで作る
bin/mobro continue <実行ID> 'ここを直して'   # 前の会話と変更を引き継いで直す
bin/mobro publish <実行ID>          # 検査を通った実行を PR にするか、続きなら同じ PR に足す
bin/mobro inspect etoki 'lint は外して'   # 準備と検査の方法を調べ直す。ふだんは要らない
```

docker の VM は、止まっていれば `bin/mobro` が起動する。mobro 専用なので、
ほかのプロジェクトの docker には影響しない。

```sh
colima stop -p mobro     # 止める。イメージとボリュームは残る
colima delete -p mobro   # VM を消す
```

VM の大きさは `MOBRO_VM_CPUS`（既定 4）と `MOBRO_VM_MEMORY`（既定 8、GiB）で変えられる。
シェルの環境変数として渡し、`.env` には書かない。

## チャットで使う

`mobro` とだけ打つと、Claude Code が mobro の案内役として開く（[Claude Code](https://claude.com/claude-code)
が要る）。「etoki の issue を見せて」「605 をやって」のように頼むと、`check` で PR を作れるかを
確かめてから、`run --dry-run` を動かして結果を説明する。権限が足りなければ、始める前に
直し方を伝える。PR を作る前には必ず確認を求める。`.env` の鍵は渡さない。

## 全体の構成

今は、すべてが自分の PC の中で動く。工程ごとに使い捨てのコンテナを起動し、要る鍵だけを渡す。
docker は、flake の環境では mobro 専用の VM で動く。

```mermaid
flowchart TB
  subgraph pc["自分の PC"]
    term["ターミナル"]
    chat["チャット<br>PC の Claude Code"]
    env[".env<br>鍵の置き場"]
    core["mobro 本体<br>Go の CLI"]
    rec[("記録<br>runs/ と repos/")]
    subgraph vm["docker"]
      withclaude["Claude の鍵だけを渡す<br>鍵の確認<br>inspect、implement"]
      withgithub["GitHub の鍵だけを渡す<br>権限の確認<br>fetch、publish"]
      nokey["鍵を渡さない<br>setup、patch<br>verify"]
    end
  end

  claude["Anthropic の API"]
  github["GitHub"]
  dist["道具と依存の配布元<br>Nix、npm など"]

  term --> chat
  term --> core
  chat --> core
  env --> core
  core <-->|"入力と結果"| rec
  core --> withclaude
  core --> withgithub
  core --> nokey
  withclaude <--> claude
  withgithub <--> github
  nokey <--> dist
```

チャットの Claude Code は、`.env` の鍵ではなく、PC のログインで Anthropic の API を使う。
手元のシェルに `GH_TOKEN` や `GITHUB_TOKEN` があっても、チャットには渡さない。
コンテナは、`runs/` のうち、その工程に要る所だけを読み書きする。MCP は、チャットにも工程にもつないでいない。
クラウドで動かすときの分け方の案は [ADR 0008](docs/adr/0008-cloud-boundaries.md) にある。まだ作っていない。

## 工程

`preflight` → `fetch` →（初めての対象だけ `inspect`）→ `setup` → `implement` → `patch` → `verify` → `publish`

`preflight` は、Claude の鍵が使えるかと、push と PR 作成の権限があるかを先に
確かめる。`--dry-run` は push と PR 作成の権限を見ず、`verify` で止まる。権限だけを
確かめるには `mobro check` を使う。`publish` だけが失敗したときと、
`--dry-run` の結果を PR にするときは、`mobro publish` で続きから行える。
issue が閉じていれば PR は作らない。

`mobro continue` は、前の実行のパッチを当てたところから、Claude の会話の続きとして
直す。前の実行は変えず、新しい実行として残す。

PR にした実行に使うと、PR のブランチの今の状態を取り直して、そこから直す。GitHub で
足された変更も残る。`mobro publish` は、同じ PR にコミットを足し、直した内容を PR に
コメントする。上書きの push はせず、PR の説明も書き換えない。直している間に PR が
進んでいたら足さずに止まる。マージ済みか閉じた PR は直せない。

工程ごとの権限は [ADR 0002](docs/adr/0002-separate-privileges-by-stage.md) にある。

## 対象リポジトリに合わせる

対象に決まった準備は要らない。初めての対象では、`inspect` の工程で Claude がリポジトリを
読み、足す道具と、準備と検査の命令を決める。変更前のコードで通ったものだけを使い、
`repos/<owner>/<repo>.json` に残して、次からはそれを使う
（[ADR 0006](docs/adr/0006-inspect-target.md)）。同じ対象の初めての実行を同時に始めると、
それぞれが調べ、先に残った方法を次から使う。

| 項目     | 中身                                                      |
| -------- | --------------------------------------------------------- |
| `tools`  | コンテナに足す道具。nixpkgs の属性名                      |
| `setup`  | 準備の命令。空なら何もしない                              |
| `verify` | 検査の命令。空なら検査なしで進め、画面と PR にそう書く    |
| `notes`  | 外した検査とその理由。PR にも書く                         |
| `generated` | 準備と検査が作るもの。対象の `.gitignore` に無くても、変更に入れない |

違っていれば、`mobro inspect <repo> '<要望>'` で調べ直すか、ファイルを書き換える。
外部のサービスや鍵、Docker、macOS が要る検査は動かせない。

## 実行の記録

画面には工程の進み具合と、Claude の発言と使った道具だけを出す。失敗した工程は
ログの最後も出す。トークンの期限が 7 日を切ったときと、パッチが CI の定義を
変えたときは警告する。最後に、Claude が許可されず断られた操作を並べる。全部を画面で見るには `--verbose` を付ける。

`runs/<実行ID>/` に残る。実行ID は、始めた日時、対象、issue の番号に、ランダムな 8 文字を
付けたもので、同じ issue を同時に始めても重ならない。

| 場所                 | 中身                                   |
| -------------------- | -------------------------------------- |
| `logs/<工程>.log`    | 工程の出力                             |
| `timings.tsv`        | 工程、終了コード、秒数                 |
| `patch/change.patch` | 元のコミットとの差                     |
| `claude/`            | Claude の全イベント、会話、最後のまとめ |
| `plan.json`、`inspect/` | 使った準備と検査の方法、調べた記録  |
| `parent`、`request/` | 続きの実行だけ。前の実行ID と依頼      |
| `pr.json`            | できた PR か、続きを足す先の PR        |
| `input/`             | 元の clone と issue                    |
| `tree/`、`check/`    | 実装した作業ツリー、検査した作業ツリー |

道具と依存は、対象ごとの docker ボリューム `mobro-nix-*` と `mobro-home-*` に残る。

画面や入り口などを足すときは、本体に入れず、コマンドを呼ぶか、この記録を読む外付けとして
作る。線の引き方は [ADR 0007](docs/adr/0007-core-and-add-ons.md) にある。

## mobro を開発する

mobro 自体に機能を足すときは、mobro のフォルダで Claude Code を開き（`mobro` のチャットではなく
`claude`）、`/feature <やりたいこと>` と打つ。issue の番号を渡すと、続きから始める。

| 段 | 出てくるもの | 人の承認 |
| --- | --- | --- |
| 1. やりたいこと | 目的のまとめ | |
| 2. 策定 | 前提、スコープ、影響、方式、完了条件 | 要る |
| 3. 分割 | PR の単位と、それに合わせた issue | 要る。issue を作る前 |
| 4. プラン | 変える場所、順番、試験 | 要る。実装の前 |
| 5. 実装 | コードと試験 | |
| 6. レビュー | 別の Claude の指摘と、その直し | |
| 7. PR | push と PR | 要る。人が読んでマージする |

issue が 1 件で済むときは、2 と 3 の承認をまとめる。手順は
[.claude/skills/feature/SKILL.md](.claude/skills/feature/SKILL.md) にある。mobro がほかの
プロジェクトで使う指示（`prompts/` と `stages/`）とは分けてある
（[ADR 0010](docs/adr/0010-development-playbook.md)）。

## テスト

本体は Go で、`cmd/mobro` にある。`bin/mobro` は、それをビルドして実行する。

`go test ./...` は `.env` の読み方と画面に出す文の作り方を確かめる。
`tests/run.sh` は docker を代役に差し替え、秘密を渡す工程と制限の掛け方、
パッチの受け渡しを確かめる。issue を読めないときの案内は、gh を代役にして工程を
直接動かし、確かめる。本物の Docker、GitHub、Claude は使わない。

PR を出すと、GitHub Actions が Linux の flake の環境で `go vet`、`go test`、`tests/run.sh`、shellcheck を動かす。
`Dockerfile` を変えた PR では、`bin/mobro build` も確かめる。鍵は渡さない。
Claude Code で mobro を直すときは、`.claude/` のフックが、作業の終わりに同じ検査を回す。
CI は macOS では回さないので、macOS だけで落ちる不具合は CI では見つからない。
Mac で `tests/run.sh` を動かすと、環境の外でも動く所を、標準の bash 3.2 で試す。
