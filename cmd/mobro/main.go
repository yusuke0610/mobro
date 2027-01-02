// mobro は issue 1 件を、工程ごとに権限を分けたコンテナで PR にする。
package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
)

const usage = `使い方:
  bin/mobro                                          チャットで操作する（Claude Code が要る）
  bin/mobro build                                    イメージを作る
  bin/mobro run [<owner>/]<repo> <issue番号> [--dry-run] [--verbose]
      --dry-run  パッチの検査まで行い、push も PR 作成もしない
      --verbose  工程のログを省かずに画面にも出す
  bin/mobro issues [<owner>/]<repo> [<issue番号>]    open な issue の一覧か、1 件の本文を出す
  bin/mobro check [<owner>/]<repo>    PR を作る権限があるかだけを確かめる。何も書き込まない
  bin/mobro inspect [<owner>/]<repo> ['<要望>'] [--verbose]
      準備と検査の方法を調べ直す。初めての対象では run が自動で調べるので、要らない
  bin/mobro continue <実行ID> '<直してほしいこと>' [--verbose]
      前の実行の会話と変更を引き継いで直す。PR にした実行なら、PR の今の状態から
      直す。push も PR 作成もしない
  bin/mobro publish <実行ID> [--verbose]
      検査を通った実行のパッチから、push と PR 作成だけを行う。PR の続きなら同じ PR に足す
`

// errUsage は引数の形の誤り。使い方を出して 2 で終わる。
var errUsage = errors.New("usage")

var issuePattern = regexp.MustCompile(`^[1-9][0-9]*$`)

// app は 1 回の呼び出しで変わらないもの。
type app struct {
	root  string // リポジトリの場所
	self  string // 案内に出す、呼ばれたときの名前
	image string
	uid   string // コンテナの中で使う uid
	// 対象に足す道具の取り寄せ先。版は flake.lock に合わせる。
	nixpkgs string
}

func newApp() (*app, error) {
	root := os.Getenv("MOBRO_ROOT")
	if root == "" {
		return nil, errors.New("bin/mobro から実行してください")
	}
	a := &app{root: root, self: os.Getenv("MOBRO_SELF"), image: os.Getenv("MOBRO_IMAGE")}
	if a.self == "" {
		a.self = "bin/mobro"
	}
	if a.image == "" {
		a.image = "mobro:latest"
	}
	// root で動かすとコンテナの中も root になるので避ける。
	uid := os.Getuid()
	if uid == 0 {
		uid = 1000
	}
	a.uid = strconv.Itoa(uid)
	var err error
	a.nixpkgs, err = lockedNixpkgs(filepath.Join(root, "flake.lock"))
	return a, err
}

func lockedNixpkgs(path string) (string, error) {
	var lock struct {
		Nodes struct {
			Nixpkgs struct {
				Locked struct{ Owner, Repo, Rev string }
			}
		}
	}
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &lock)
	}
	l := lock.Nodes.Nixpkgs.Locked
	if err != nil || l.Rev == "" {
		return "", fmt.Errorf("nixpkgs の版が読めません: %s", path)
	}
	return "github:" + l.Owner + "/" + l.Repo + "/" + l.Rev, nil
}

func main() {
	watchSignals()
	err := dispatch(os.Args[1:])
	var exit exitError
	switch {
	case err == nil:
	case interrupted():
		fmt.Fprintln(os.Stderr, "mobro: 中断しました")
		os.Exit(130)
	case errors.Is(err, errUsage):
		fmt.Fprint(os.Stderr, usage)
		os.Exit(2)
	case errors.As(err, &exit):
		os.Exit(int(exit))
	default:
		fmt.Fprintf(os.Stderr, "mobro: %v\n", err)
		os.Exit(1)
	}
}

func dispatch(args []string) error {
	a, err := newApp()
	if err != nil {
		return err
	}
	if len(args) == 0 {
		if !isTerminal(os.Stdin) || !isTerminal(os.Stdout) {
			return errUsage
		}
		return a.chat()
	}
	command, rest := args[0], args[1:]
	switch command {
	case "build":
		if len(rest) > 0 {
			return errUsage
		}
		return a.build()
	case "run":
		return a.run(rest)
	case "continue":
		return a.continueRun(rest)
	case "work": // VM の中で mobro が呼ぶので、使い方には出さない
		return a.work(rest)
	case "publish":
		return a.publish(rest)
	case "issues":
		return a.issues(rest)
	case "check":
		return a.check(rest)
	case "inspect":
		return a.inspectRepo(rest)
	case "-h", "--help", "help":
		fmt.Print(usage)
		return nil
	default:
		return errUsage
	}
}

// parseArgs は位置引数を max 個まで受け取り、flags にある旗を立てる。
func parseArgs(args []string, max int, flags map[string]*bool) ([]string, error) {
	var positional []string
	for _, arg := range args {
		if flag, ok := flags[arg]; ok {
			*flag = true
			continue
		}
		if strings.HasPrefix(arg, "-") {
			return nil, fmt.Errorf("知らない引数です: %s", arg)
		}
		if len(positional) == max {
			return nil, fmt.Errorf("引数が多すぎます: %s", arg)
		}
		positional = append(positional, arg)
	}
	return positional, nil
}

func (a *app) issues(args []string) error {
	if len(args) != 1 && len(args) != 2 {
		return errUsage
	}
	issue := ""
	if len(args) == 2 {
		issue = args[1]
	}
	if issue != "" && !issuePattern.MatchString(issue) {
		return fmt.Errorf("issue 番号が数字ではありません: %s", issue)
	}
	if err := need("docker"); err != nil {
		return err
	}
	cfg, err := loadConfig(a.root)
	if err != nil {
		return err
	}
	repo, err := cfg.resolveRepo(args[0])
	if err != nil {
		return err
	}
	if cfg.readToken == "" {
		return errors.New(".env に MOBRO_GITHUB_READ_TOKEN が必要です")
	}
	if err := a.requireImage(os.Stderr); err != nil {
		return err
	}
	j := &job{app: a, cfg: cfg, repo: repo, issue: issue, runID: fmt.Sprintf("issues-%d", os.Getpid())}
	return j.once("issues", ghToken(cfg.readToken))
}

// check は、書き込みトークンで PR を作れるかだけを確かめる。run --dry-run は書き込み
// トークンを使わないので、権限の不足に気づくのが、実装を終えて PR にするときになる。
func (a *app) check(args []string) error {
	positional, err := parseArgs(args, 1, nil)
	if err != nil {
		return err
	}
	if len(positional) != 1 {
		return errUsage
	}
	if err := need("docker"); err != nil {
		return err
	}
	cfg, err := loadConfig(a.root)
	if err != nil {
		return err
	}
	repo, err := cfg.resolveRepo(positional[0])
	if err != nil {
		return err
	}
	if cfg.writeToken == "" {
		return errors.New(".env に MOBRO_GITHUB_WRITE_TOKEN がありません。PR を作るには要ります。必要な権限は .env.example にあります")
	}
	if err := a.requireImage(os.Stderr); err != nil {
		return err
	}
	j := &job{app: a, cfg: cfg, repo: repo, runID: fmt.Sprintf("check-%d", os.Getpid())}
	return j.once("preflight-write", ghToken(cfg.writeToken))
}

// once は、runs/ に記録を残さずに 1 工程だけを動かし、出力を画面に出す。
func (j *job) once(script string, s *secret) error {
	if code := j.container(script, s, nil, &plainWriter{w: os.Stdout}, &plainWriter{w: os.Stderr}); code != 0 {
		return exitError(code)
	}
	return nil
}

// exitError は、子が理由を出し終えた失敗。同じ終了コードで黙って終わる。
type exitError int

func (e exitError) Error() string {
	return fmt.Sprintf("終了コード %d で失敗しました", int(e))
}

// plainWriter は改行とタブのほかの制御文字を落とす。外から来た文に端末を操作させない。
type plainWriter struct{ w io.Writer }

func (p *plainWriter) Write(b []byte) (int, error) {
	if _, err := p.w.Write(plain(b)); err != nil {
		return 0, err
	}
	return len(b), nil
}

func plain(b []byte) []byte {
	out := make([]byte, 0, len(b))
	for _, c := range b {
		if c == '\n' || c == '\t' || (c >= 0x20 && c != 0x7f) {
			out = append(out, c)
		}
	}
	return out
}
