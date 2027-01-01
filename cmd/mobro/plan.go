package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"unicode"
)

// plan は、対象ごとに決めた準備と検査の方法（ADR 0006）。
type plan struct {
	Tools  []string `json:"tools"`  // 足す道具。nixpkgs の属性名
	Setup  string   `json:"setup"`  // 空なら準備は要らない
	Verify string   `json:"verify"` // 空なら検査は無い
	Notes  string   `json:"notes"`  // 利用者と PR を読む人に伝えること
	// 準備と検査が作るもの。対象の .gitignore に無くても、変更に入れない。
	Generated []string `json:"generated,omitempty"`
}

// 名前は Nix の式に入れるので、式として読まれる文字を通さない。
var toolPattern = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_-]*(\.[A-Za-z_][A-Za-z0-9_-]*)*$`)

// planPath は、対象ごとの方法を、次の実行でも使うために残す場所。
func (a *app) planPath(repo string) string {
	return filepath.Join(a.root, "repos", filepath.FromSlash(repo)+".json")
}

// readPlan は、残した方法を読む。無ければ nil を返す。
func readPlan(path string) (*plan, error) {
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	p := &plan{}
	if err == nil {
		err = json.Unmarshal(b, p)
	}
	if err != nil {
		return nil, fmt.Errorf("準備と検査の方法が読めません: %s", path)
	}
	for _, tool := range p.Tools {
		if !toolPattern.MatchString(tool) {
			return nil, fmt.Errorf("道具の名前が nixpkgs の属性名の形ではありません: %q（%s）", tool, path)
		}
	}
	if strings.ContainsFunc(p.Setup+p.Verify, unicode.IsControl) {
		return nil, fmt.Errorf("準備と検査の命令は 1 行で書いてください: %s", path)
	}
	return p, nil
}

func (p *plan) print(indent string) {
	verify := p.Verify
	if verify == "" {
		verify = "なし"
	}
	for _, row := range [][2]string{
		{"準備", p.Setup}, {"検査", verify}, {"足す道具", strings.Join(p.Tools, " ")}, {"メモ", p.Notes},
	} {
		if row[1] != "" {
			fmt.Printf("%s%s: %s\n", indent, row[0], flat(row[1]))
		}
	}
}

// planEnv は、準備と検査の方法を工程に伝える。
func (j *job) planEnv() []string {
	return []string{
		"-e", "TOOLS=" + strings.Join(j.plan.Tools, " "), "-e", "NIXPKGS=" + j.nixpkgs,
		"-e", "SETUP_CMD=" + j.plan.Setup, "-e", "VERIFY_CMD=" + j.plan.Verify,
		"-e", "PLAN_NOTES=" + flat(j.plan.Notes),
	}
}

// maxAttempts は、案を試す回数。最後の案は、確実に通るものだけにさせる。
const maxAttempts = 3

// inspect は、準備と検査の方法を Claude に決めさせ、変更前のコードで通ることを確かめてから残す。
// 変更前から通らない検査を使うと、あとの失敗が変更のせいか分からないため。
// auto は、頼まれなくても、初めての対象なので調べるとき。どの案も通らなければ検査なしで進み、次の実行で調べ直せるよう、
// それは残さない。調べている間にほかの実行が残した方法は、利用者の要望かもしれないので上書きしない。
func (j *job) inspect(request string, auto bool) stage {
	return stage{"inspect", "準備と検査の方法を調べて試す", func(out io.Writer) int {
		fail := func(err error) int {
			fmt.Fprintln(out, err)
			return 1
		}
		var history strings.Builder
		if request != "" {
			fmt.Fprintf(&history, "\n## 利用者の要望\n\n%s\n", request)
			if j.plan != nil {
				current, _ := json.Marshal(j.plan)
				fmt.Fprintf(&history, "\n今の方法は次のとおり。要望に関わらない所は変えない。\n\n%s\n", current)
			}
		}
		for n := 1; n <= maxAttempts; n++ {
			if n == maxAttempts {
				history.WriteString("\n## 次が最後の案です\n\n通ると分かっているものだけを残す。通らない検査は外し、何も残らなければ空にして、理由を `notes` に書く。\n")
			}
			if err := os.WriteFile(j.path("inspect", "history.md"), []byte(history.String()), 0o666); err != nil {
				return fail(err)
			}
			fmt.Fprintf(out, "== %d 回目の案\n", n)
			if code := j.container("inspect", j.claude, join(
				j.mount("input/src", "/src:ro"), j.mount("inspect", "/out")), out, out); code != 0 {
				return code
			}
			proposal, err := os.ReadFile(j.path("inspect", "plan.json"))
			if err != nil {
				return fail(err)
			}
			problem := ""
			if p, err := readPlan(j.path("inspect", "plan.json")); err != nil {
				problem = err.Error()
			} else {
				j.plan = p
				fmt.Printf("    %d 回目の案を、変更前のコードで試します\n", n)
				p.print("      ")
				if problem, err = j.try(n, out); err != nil {
					return fail(err)
				}
				if problem == "" {
					if err := writeJSON(j.path("plan.json"), p); err != nil {
						return fail(err)
					}
					if _, err := os.Stat(j.planPath(j.repo)); auto && err == nil {
						fmt.Println("    調べている間に別の方法が残されたので、次の実行からはそちらを使います")
					} else if err := writeJSON(j.planPath(j.repo), p); err != nil {
						return fail(err)
					}
					return 0
				}
			}
			fmt.Println("    使えなかったので、理由を伝えて考え直させます")
			fmt.Fprintf(&history, "\n## %d 回目の案は使えませんでした\n\n%s\n%s\n", n, proposal, problem)
		}
		if !auto {
			fmt.Fprintf(out, "%d 回試しましたが、どの案も通りませんでした\n", maxAttempts)
			return 1
		}
		j.plan = &plan{Notes: fmt.Sprintf("準備と検査の方法を %d 回試したが、どれも通らなかった", maxAttempts)}
		if err := writeJSON(j.path("plan.json"), j.plan); err != nil {
			return fail(err)
		}
		return 0
	}, false}
}

// try は、変更前のコードで j.plan を試し、使えない理由を返す。使えるなら空。
// 本番の検査と同じスクリプトを使い、秘密は渡さない。
func (j *job) try(n int, out io.Writer) (problem string, err error) {
	dir := fmt.Sprintf("inspect/try-%d", n)
	if err := j.mkdir(dir); err != nil {
		return "", err
	}
	// 依存まで入って大きいので、ログだけを残す。消せなくても、この実行には響かない。
	defer os.RemoveAll(j.path(dir))
	logPath := j.path(dir + ".log")
	log, err := os.Create(logPath)
	if err != nil {
		return "", err
	}
	defer log.Close()
	w := io.MultiWriter(out, log)
	if j.container("verify", nil, join(
		[]string{"-e", "TRY=1"}, j.planEnv(),
		j.mount("input", "/input:ro"), j.mount(dir, "/check"), j.volumes()), w, w) != 0 {
		return "動かすと失敗しました。出力の最後:\n\n```\n" + logTail(logPath, 60) + "```", nil
	}

	if code := j.container("leftovers", nil, join(
		[]string{"--network", "none"},
		j.mount("input", "/input:ro"), j.mount(dir, "/check:ro"), j.mount("inspect", "/out")), out, out); code != 0 {
		return "", fmt.Errorf("命令が作ったファイルを調べられませんでした（終了コード %d）", code)
	}
	var left struct{ Generated, Rewritten []string }
	b, err := os.ReadFile(j.path("inspect", "leftovers.json"))
	if err == nil {
		err = json.Unmarshal(b, &left)
	}
	if err != nil {
		return "", err
	}
	j.plan.Generated = left.Generated
	if len(left.Rewritten) == 0 {
		return "", nil
	}
	// 書き換えたものは、実装の変更と見分けられず PR に混ざる。避けられない対象もあるので、直させるのは一度だけ。
	files := flat(strings.Join(left.Rewritten, "、"))
	if n == 1 {
		return "通りましたが、git で管理しているファイルを書き換えました: " + files +
			"\n書き換えない命令にしてください（例: npm ci、--frozen-lockfile、--locked）。避けられなければ、同じ案を出してください。", nil
	}
	j.plan.Notes = strings.TrimSpace(j.plan.Notes + " 準備か検査が次のファイルを書き換えるので、変更に混ざることがある: " + files)
	return "", nil
}

// inspectRepo は、対象を調べ直して、準備と検査の方法を決め直す。
func (a *app) inspectRepo(args []string) error {
	j := &job{app: a, dryRun: true}
	positional, err := parseArgs(args, 2, map[string]*bool{"--verbose": &j.verbose})
	if err != nil {
		return err
	}
	if len(positional) == 0 {
		return errUsage
	}
	request := ""
	if len(positional) == 2 {
		request = strings.TrimSpace(positional[1])
	}
	if err := need("docker"); err != nil {
		return err
	}
	if j.cfg, err = loadConfig(a.root); err != nil {
		return err
	}
	if j.repo, err = j.cfg.resolveRepo(positional[0]); err != nil {
		return err
	}
	if j.claude, err = j.cfg.claudeKey(); err != nil {
		return err
	}
	if j.cfg.readToken == "" {
		return errors.New(".env に MOBRO_GITHUB_READ_TOKEN が必要です")
	}
	if j.plan, err = readPlan(a.planPath(j.repo)); err != nil {
		return err
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}
	if err := j.prepare("inspect"); err != nil {
		return err
	}
	fmt.Printf("%s の準備と検査の方法を調べます\n", j.repo)
	fmt.Printf("ログ: %s\n\n", j.path("logs"))
	if err := j.runStages([]stage{j.preflight(), j.fetch(), j.inspect(request, false)}); err != nil {
		return err
	}
	fmt.Printf("\n次の実行から、この方法を使います。\n記録: %s\n", a.planPath(j.repo))
	return nil
}

// writeJSON は、人が読んで直せる形で残す。
// 書き終えた一時ファイルで置き換えるので、同時に読む実行には途中が見えず、同時に書いても混ざらない。
func writeJSON(path string, v any) error {
	dir, name := filepath.Split(path)
	if err := os.MkdirAll(dir, 0o777); err != nil {
		return err
	}
	// os.CreateTemp は持ち主しか読めないファイルを作り、コンテナの中の利用者が読めなくなるので使わない。
	tmp := filepath.Join(dir, "."+name+"."+randomSuffix()+".tmp")
	f, err := os.OpenFile(tmp, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0o666)
	if err != nil {
		return err
	}
	defer os.Remove(tmp) // 置き換えたあとは、もう無い
	enc := json.NewEncoder(f)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := errors.Join(enc.Encode(v), f.Close()); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}
