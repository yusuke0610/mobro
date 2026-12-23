package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

var (
	runIDPattern  = regexp.MustCompile(`^[0-9]{8}-[0-9]{6}-[A-Za-z0-9._-]+$`)
	unsafeInRunID = regexp.MustCompile(`[^A-Za-z0-9_.-]`)
)

func (a *app) run(args []string) error {
	j := &job{app: a}
	positional, err := parseArgs(args, 2, map[string]*bool{"--dry-run": &j.dryRun, "--verbose": &j.verbose})
	if err != nil {
		return err
	}
	if len(positional) != 2 {
		return errUsage
	}
	j.issue = positional[1]
	if !issuePattern.MatchString(j.issue) {
		return fmt.Errorf("issue 番号が数字ではありません: %s", j.issue)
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
	// 実装まで済ませてから鍵の不足で落ちないよう、先に見る。
	if !j.dryRun && j.cfg.writeToken == "" {
		return errors.New(".env に MOBRO_GITHUB_WRITE_TOKEN が必要です（--dry-run なら不要）")
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}
	if err := j.prepare(); err != nil {
		return err
	}

	fmt.Printf("%s の issue #%s を実装します\n", j.repo, j.issue)
	fmt.Printf("ログ: %s\n\n", j.path("logs"))
	stages := []stage{j.preflight(), j.fetch(), j.setup(), j.implement(), j.patch(), j.verify()}
	if !j.dryRun {
		stages = append(stages, j.publishStage())
	}
	if err := j.runStages(stages); err != nil {
		return err
	}
	j.report()
	if j.dryRun {
		fmt.Printf("dry-run なので push と PR 作成はしていません。%s publish %s で PR にできます\n", j.self, j.runID)
	}
	return nil
}

// prepare は実行ID を決め、記録の置き場を作る。
func (j *job) prepare() error {
	_, name, _ := strings.Cut(j.repo, "/")
	j.runID = time.Now().Format("20060102-150405") + "-" + unsafeInRunID.ReplaceAllString(name, "-") + "-" + j.issue
	j.dir = filepath.Join(j.root, "runs", j.runID)
	key := strings.ReplaceAll(j.repo, "/", "-") + "-" + j.uid
	j.nixVolume, j.homeVol = "mobro-nix-"+key, "mobro-home-"+key

	if err := os.MkdirAll(filepath.Join(j.root, "runs"), 0o777); err != nil {
		return err
	}
	if err := os.Mkdir(j.dir, 0o777); err != nil {
		return err
	}
	for _, dir := range []string{"input", "tree", "claude", "patch", "check", "logs"} {
		if err := os.Mkdir(j.path(dir), 0o777); err != nil {
			return err
		}
		if os.Getuid() == 0 && dir != "logs" {
			uid, err := strconv.Atoi(j.uid)
			if err != nil {
				return err
			}
			if err := os.Chown(j.path(dir), uid, -1); err != nil {
				return err
			}
		}
	}
	return nil
}

func (j *job) runStages(stages []stage) error {
	j.stageCount = len(stages)
	for _, s := range stages {
		if err := j.runStage(s); err != nil {
			return err
		}
	}
	return nil
}

func (a *app) publish(args []string) error {
	j := &job{app: a}
	positional, err := parseArgs(args, 1, map[string]*bool{"--verbose": &j.verbose})
	if err != nil {
		return err
	}
	if len(positional) != 1 {
		return errUsage
	}
	j.runID = positional[0]
	if !runIDPattern.MatchString(j.runID) {
		return fmt.Errorf("実行ID が正しくありません: %s", j.runID)
	}
	j.dir = filepath.Join(a.root, "runs", j.runID)
	if info, err := os.Stat(j.dir); err != nil || !info.IsDir() {
		return fmt.Errorf("実行の記録がありません: %s", j.dir)
	}
	if !j.succeeded("verify") {
		return fmt.Errorf("検査を通っていない実行です: %s", j.runID)
	}
	if j.succeeded("publish") {
		return fmt.Errorf("もう PR にした実行です: %s", j.runID)
	}

	if err := need("docker"); err != nil {
		return err
	}
	if j.cfg, err = loadConfig(a.root); err != nil {
		return err
	}
	if j.cfg.readToken == "" {
		return errors.New(".env に MOBRO_GITHUB_READ_TOKEN が必要です")
	}
	if j.cfg.writeToken == "" {
		return errors.New(".env に MOBRO_GITHUB_WRITE_TOKEN が必要です")
	}
	if err := j.readIssue(); err != nil {
		return err
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}

	fmt.Printf("%s の issue #%s のパッチを PR にします\n", j.repo, j.issue)
	if err := j.runStages([]stage{j.publishStage()}); err != nil {
		return err
	}
	j.report()
	return nil
}

// succeeded は、その工程が一度でも成功したかを返す。
func (j *job) succeeded(name string) bool {
	b, _ := os.ReadFile(j.path("timings.tsv"))
	for line := range strings.Lines(string(b)) {
		if strings.HasPrefix(line, name+"\t0\t") {
			return true
		}
	}
	return false
}

// readIssue は、記録した issue から対象と番号を戻す。
func (j *job) readIssue() error {
	path := j.path("input", "issue.json")
	var issue struct {
		Number        int    `json:"number"`
		RepositoryURL string `json:"repository_url"`
	}
	b, err := os.ReadFile(path)
	if err == nil {
		err = json.Unmarshal(b, &issue)
	}
	j.repo = strings.TrimPrefix(issue.RepositoryURL, "https://api.github.com/repos/")
	j.issue = strconv.Itoa(issue.Number)
	if err != nil || !repoPattern.MatchString(j.repo) || !issuePattern.MatchString(j.issue) {
		return fmt.Errorf("issue の記録が読めません: %s", path)
	}
	return nil
}

func (j *job) report() {
	fmt.Print("\n成功しました\n")
	section := func(title, path string) {
		if b, _ := os.ReadFile(path); len(b) > 0 {
			fmt.Printf("\n--- %s\n%s", title, plain(b))
		}
	}
	section("Claude のまとめ", j.path("claude", "summary.md"))
	section("変わったファイル", j.path("patch", "change.stat"))
	fmt.Printf("\nパッチ: %s\n", j.path("patch", "change.patch"))
	if denied := deniedTools(j.path("claude", "events.jsonl")); len(denied) > 0 {
		fmt.Printf("\n--- Claude が許可されず断られた操作（許可は stages/implement.sh で決める）\n%s\n\n", strings.Join(denied, "\n"))
	}
	// publish の最後の行が PR の URL になる。
	if b, _ := os.ReadFile(j.path("logs", "publish.log")); len(b) > 0 {
		lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
		fmt.Printf("PR: %s\n", plain([]byte(lines[len(lines)-1])))
	}
}
