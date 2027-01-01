# mobro の開発

GitHub の issue 1 件を PR にする道具。使い方と工程は README.md、決めたことと理由は docs/adr/ にある。

mobro 自体の開発の指示は、このファイルと `.claude/` に置く。`prompts/` と `stages/` は、mobro がほかのプロジェクトで使う指示なので、混ぜない（ADR 0010）。
機能を足す手順は `.claude/skills/feature/SKILL.md` にあり、利用者が `/feature` と打ったときに使う。

## 検査

```sh
go vet ./... && go test ./... && tests/run.sh && shellcheck bin/mobro stages/*.sh tests/run.sh .claude/hooks/*.sh
```

Claude Code では、コードを変えて作業を終えるときに、フックが同じ検査を回す（`.claude/hooks/check.sh`）。

要る道具は go（1.26）、jq、shellcheck だけ。本物の Docker と Claude は使わない。
Mac では flake.nix の環境に入って動かす。Linux では、この道具と bash 4 以上があれば入らなくてよい（環境は colima と docker まで取り寄せて重い）。

## 守ること

- 工程ごとの秘密と権限は ADR 0002 の表に従う。変えるなら、表と tests/run.sh も直す。
- GitHub のトークンを持つ工程では、対象のコードを動かさない。
- 鍵の値を、画面、ログ、コマンドの引数に出さない。`.env` の誤りを伝える文にも載せない。
- 外から来た文（issue、対象のコード、Claude の出力）は、制御文字を落としてから画面に出す。
- 本体は Go の標準ライブラリだけで書く。コンテナの中の工程は bash で書く。
- 動かす環境は flake.nix だけを前提にし、macOS の bash 3.2 には合わせない（ADR 0009）。ただし、環境の外でも動く `.claude/hooks/` と、go が無いときの案内を出すまでの `bin/mobro` は、3.2 でも動く書き方にする。変数のすぐ後ろに全角文字が続くときは `${name}` と書く。
- 機能を足す前に、本体か外付けかを ADR 0007 の線で決める。外付けには本体の鍵を渡さず、`bin/mobro` を呼ぶか、記録（`runs/` と `repos/`）を読むだけにする。
- 画面の文、コメント、文書は日本語で書く。使う人はコードを読まないので、画面の文は短く、普通の言葉にする。
- 命令や工程を変えたら、README.md、prompts/chat.md、prompts/chat-settings.json も合わせる。
- 振る舞いを変えたら tests/run.sh か cmd/mobro のテストを足す。方針を変えたら ADR を足す。
- ADR は、触る所に関わるものだけをファイル名で選んで読む。全部は開かない。
