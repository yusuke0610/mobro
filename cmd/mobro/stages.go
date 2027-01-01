package main

import (
	"bytes"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// job は issue 1 件の実行。
type job struct {
	*app
	cfg       *config
	plan      *plan
	claude    *secret
	repo      string
	issue     string
	runID     string
	dir       string // runs/<実行ID>
	dryRun    bool
	verbose   bool
	nixVolume string
	homeVol   string

	// 続きの実行のときだけ入る。
	parent   *job
	resumeID string
	// 反映する先の PR。新しく PR を作る実行では nil。
	pr *pullRequest
	// PR の今の状態から始めるとき true。前の変更は PR に入っているので、パッチを当てない。
	fromPR bool

	stageNo, stageCount int
}

func (j *job) path(elem ...string) string {
	return filepath.Join(append([]string{j.dir}, elem...)...)
}

// mount は実行の記録の下の dir を target に見せる。
func (j *job) mount(dir, target string) []string {
	return []string{"-v", j.path(dir) + ":" + target}
}

// parentMount は、続きの実行のときだけ、前の実行の dir を /parent の下に読み取り専用で見せる。
func (j *job) parentMount(dir string) []string {
	if j.parent == nil {
		return nil
	}
	return j.parent.mount(dir, "/parent/"+dir+":ro")
}

// volumes は、対象ごとに次の実行でも使う道具と依存の置き場。
func (j *job) volumes() []string {
	return []string{"-v", j.nixVolume + ":/nix", "-v", j.homeVol + ":/home/mobro"}
}

func join(parts ...[]string) []string {
	var out []string
	for _, p := range parts {
		out = append(out, p...)
	}
	return out
}

// stage は 1 工程。run は終了コードを返す。
type stage struct {
	name string
	desc string
	run  func(out io.Writer) int
	// 対象のコードが動かない工程だけ true。動く工程の出力は、mobro の警告に
	// 見せかけられるので画面に拾わない。
	trusted bool
}

func (j *job) preflight() stage {
	return stage{"preflight", "鍵と権限を確かめる", func(out io.Writer) int {
		// 秘密ごとにコンテナを分ける。一度に直せるよう、失敗しても残りを確かめる。
		code := 0
		if j.container("preflight-claude", j.claude, nil, out, out) != 0 {
			code = 1
		}
		if j.parent != nil && j.container("check-issue", ghToken(j.cfg.readToken), nil, out, out) != 0 {
			code = 1
		}
		if !j.dryRun && j.container("preflight-write", ghToken(j.cfg.writeToken), nil, out, out) != 0 {
			code = 1
		}
		return code
	}, true}
}

func (j *job) fetch() stage {
	return stage{"fetch", "コードと issue を取得する", func(out io.Writer) int {
		return j.container("fetch", ghToken(j.cfg.readToken), j.mount("input", "/input"), out, out)
	}, true}
}

func (j *job) setup() stage {
	var previous []string
	if !j.fromPR {
		previous = j.parentMount("patch")
	}
	return stage{"setup", "道具と依存を準備する", func(out io.Writer) int {
		return j.container("setup", nil, join(j.planEnv(), previous,
			j.mount("input", "/input:ro"), j.mount("tree", "/tree"), j.volumes()), out, out)
	}, false}
}

func (j *job) implement() stage {
	desc := "Claude が実装する"
	var resume []string
	if j.parent != nil {
		desc = "Claude が続きから直す"
		resume = join([]string{"-e", "RESUME_ID=" + j.resumeID}, j.parentMount("claude"), j.mount("request", "/request:ro"))
	}
	return stage{"implement", desc, func(out io.Writer) int {
		return j.container("implement", j.claude, join(
			j.planEnv(), resume, []string{"-e", noDevHooks},
			j.mount("input", "/input:ro"), j.mount("tree", "/tree"), j.mount("claude", "/out"), j.volumes()), out, out)
	}, false}
}

func (j *job) patch() stage {
	return stage{"patch", "変更をパッチにする", func(out io.Writer) int {
		return j.container("patch", nil, join(
			[]string{"--network", "none"}, j.mount("plan.json", "/plan.json:ro"),
			j.mount("input", "/input:ro"), j.mount("tree", "/tree:ro"), j.mount("patch", "/patch")), out, out)
	}, true}
}

func (j *job) verify() stage {
	return stage{"verify", "パッチだけを当てて検査する", func(out io.Writer) int {
		return j.container("verify", nil, join(j.planEnv(),
			j.mount("input", "/input:ro"), j.mount("patch", "/patch:ro"), j.mount("check", "/check"), j.volumes()), out, out)
	}, false}
}

func (j *job) publishStage() stage {
	desc := "push して PR を作る"
	if j.pr != nil {
		desc = fmt.Sprintf("PR #%d に足す", j.pr.Number)
	}
	return stage{"publish", desc, func(out io.Writer) int {
		if code := j.container("check-issue", ghToken(j.cfg.readToken), nil, out, out); code != 0 {
			return code
		}
		var checks []string
		if j.plan != nil { // 前の版の実行には無い
			checks = j.planEnv()
		}
		return j.container("publish", ghToken(j.cfg.writeToken), join(checks,
			j.mount("input", "/input:ro"), j.mount("patch", "/patch:ro"), j.mount("claude", "/claude:ro")), out, out)
	}, false}
}

// runStage は 1 工程を動かし、ログと所要時間を残す。
func (j *job) runStage(s stage) error {
	j.stageNo++
	fmt.Printf("[%d/%d] %s: %s\n", j.stageNo, j.stageCount, s.name, s.desc)

	logPath := j.path("logs", s.name+".log")
	log, err := os.Create(logPath)
	if err != nil {
		return err
	}
	defer log.Close()

	start := time.Now()
	seconds := func() int { return int(time.Since(start).Seconds()) }
	var code int
	switch {
	case j.verbose:
		code = s.run(io.MultiWriter(log, os.Stdout))
	case s.name == "implement" || s.name == "inspect":
		progress := &lineWriter{line: printProgress}
		code = s.run(io.MultiWriter(log, progress))
		progress.flush()
	default:
		stop := startTicker()
		code = s.run(log)
		stop()
	}
	if err := j.recordTiming(s.name, code, seconds()); err != nil {
		return err
	}

	if code != 0 {
		if !j.verbose {
			fmt.Fprintf(os.Stderr, "--- ログの最後\n%s---\n", logTail(logPath, 20))
		}
		if s.name == "publish" {
			fmt.Fprintf(os.Stderr, "原因を直したら、%s publish %s でここだけやり直せます\n", j.self, j.runID)
		}
		if s.name == "setup" {
			fmt.Fprintf(os.Stderr, "準備の方法が合っていないなら、%s inspect %s で調べ直せます\n", j.self, j.repo)
		}
		if s.name == "verify" {
			fmt.Fprintf(os.Stderr, "続きから直すなら、%s continue %s '直してほしいこと'\n", j.self, j.runID)
		}
		return fmt.Errorf("%s が失敗しました（終了コード %d、%d 秒）。ログ: %s", s.name, code, seconds(), logPath)
	}
	if interrupted() {
		return errInterrupted
	}
	if s.trusted && !j.verbose {
		printWarnings(logPath)
	}
	if s.name == "inspect" {
		fmt.Println("    決めた方法:")
		j.plan.print("      ")
	}
	fmt.Printf("    完了（%d 秒）\n", seconds())
	return nil
}

func (j *job) recordTiming(name string, code, seconds int) error {
	f, err := os.OpenFile(j.path("timings.tsv"), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o666)
	if err != nil {
		return err
	}
	if _, err := fmt.Fprintf(f, "%s\t%d\t%d\n", name, code, seconds); err != nil {
		f.Close()
		return err
	}
	return f.Close()
}

// startTicker は、端末でだけ経過秒を出す。返す関数で止めて行を消す。
func startTicker() (stop func()) {
	if !isTerminal(os.Stdout) {
		return func() {}
	}
	done, finished := make(chan struct{}), make(chan struct{})
	go func() {
		defer close(finished)
		tick := time.NewTicker(time.Second)
		defer tick.Stop()
		for n := 0; ; n++ {
			fmt.Printf("\r    %d 秒経過", n)
			select {
			case <-tick.C:
			case <-done:
				fmt.Print("\r\033[K")
				return
			}
		}
	}()
	return func() { close(done); <-finished }
}

// logTail はログの最後の n 行を、1 行 300 字までで返す。
func logTail(path string, n int) string {
	b, err := os.ReadFile(path)
	if err != nil || len(b) == 0 {
		return ""
	}
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	var out strings.Builder
	for _, line := range lines[max(0, len(lines)-n):] {
		out.Write(plain([]byte(truncate(line, 300, ""))))
		out.WriteByte('\n')
	}
	return out.String()
}

func printWarnings(path string) {
	b, _ := os.ReadFile(path)
	for line := range bytes.Lines(b) {
		if bytes.HasPrefix(line, []byte("警告: ")) {
			fmt.Printf("    %s\n", plain(bytes.TrimSuffix(line, []byte("\n"))))
		}
	}
}

// lineWriter は書かれたものを 1 行ずつ line に渡す。
type lineWriter struct {
	line func([]byte)
	rest []byte
}

func (w *lineWriter) Write(b []byte) (int, error) {
	w.rest = append(w.rest, b...)
	for {
		i := bytes.IndexByte(w.rest, '\n')
		if i < 0 {
			return len(b), nil
		}
		w.line(w.rest[:i])
		w.rest = w.rest[i+1:]
	}
}

func (w *lineWriter) flush() {
	if len(w.rest) > 0 {
		w.line(w.rest)
		w.rest = nil
	}
}
