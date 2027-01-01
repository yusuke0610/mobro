package main

import (
	"crypto/rand"
	"encoding/hex"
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
	if j.plan, err = readPlan(a.planPath(j.repo)); err != nil {
		return err
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}
	if err := j.prepare(j.issue); err != nil {
		return err
	}

	fmt.Printf("%s の issue #%s を実装します\n", j.repo, j.issue)
	j.printStart()
	stages := append([]stage{j.preflight(), j.fetch()}, j.toVerify()...)
	if !j.dryRun {
		stages = append(stages, j.publishStage())
	}
	if err := j.runStages(stages); err != nil {
		return err
	}
	j.report()
	if j.dryRun {
		j.printNext()
		return nil
	}
	return j.finishPR()
}

// toVerify は、取得のあとから検査までの工程を返す。GitHub の鍵は使わない。
func (j *job) toVerify() []stage {
	var stages []stage
	if j.plan == nil {
		stages = append(stages, j.inspect("", true))
	}
	return append(stages, j.setup(), j.implement(), j.patch(), j.verify())
}

// finishPR は、できた PR を残し、直したくなったときの次の手を出す。
func (j *job) finishPR() error {
	if err := j.recordPR(); err != nil {
		return err
	}
	fmt.Printf("\nPR を見て直したくなったら:\n  %s continue %s '直してほしいこと'\n", j.self, j.runID)
	return nil
}

// printNext は、PR を作らずに終わった実行の次の手を出す。
func (j *job) printNext() {
	state, next := "まだ PR は作っていません。", "PR にする:    "
	if j.pr != nil {
		state, next = fmt.Sprintf("まだ PR #%d には足していません。", j.pr.Number), "PR に足す:    "
	}
	fmt.Printf("\n%s\n  %s %s publish %s\n  続きから直す: %s continue %s '直してほしいこと'\n",
		state, next, j.self, j.runID, j.self, j.runID)
}

// printStart は、これからすることの前提を出す。方法が決まっていなければ、inspect のあとに出る。
func (j *job) printStart() {
	if j.plan != nil {
		j.plan.print("")
	}
	fmt.Printf("ログ: %s\n\n", j.path("logs"))
}

// prepare は実行ID を決め、記録の置き場を作る。
func (j *job) prepare(label string) error {
	_, name, _ := strings.Cut(j.repo, "/")
	j.setVolumes()

	runs := filepath.Join(j.root, "runs")
	if err := os.MkdirAll(runs, 0o777); err != nil {
		return err
	}
	prefix := time.Now().Format("20060102-150405") + "-" + unsafeInRunID.ReplaceAllString(name, "-") + "-" + label
	var err error
	if j.runID, err = newRunDir(runs, prefix, randomSuffix); err != nil {
		return err
	}
	j.dir = filepath.Join(runs, j.runID)
	for _, dir := range []string{"input", "inspect", "tree", "claude", "patch", "check", "logs"} {
		if err := j.mkdir(dir); err != nil {
			return err
		}
	}
	if j.plan == nil {
		return nil
	}
	return writeJSON(j.path("plan.json"), j.plan)
}

// setVolumes は、対象ごとに使い回すボリュームの名前を決める。
func (j *job) setVolumes() {
	key := strings.ReplaceAll(j.repo, "/", "-") + "-" + j.uid
	j.nixVolume, j.homeVol = "mobro-nix-"+key, "mobro-home-"+key
}

// newRunDir は、prefix の後ろに suffix を付けた名前で置き場を作り、その名前を返す。
// 同じ名前がもうあれば、前の記録に混ぜず、suffix を変えて作り直す。
func newRunDir(runs, prefix string, suffix func() string) (string, error) {
	for {
		id := prefix + "-" + suffix()
		if err := os.Mkdir(filepath.Join(runs, id), 0o777); !errors.Is(err, os.ErrExist) {
			return id, err
		}
	}
}

// randomSuffix はランダムな 8 文字を返す。実行ID はコンテナとブランチの名前にもなるので、
// 同じ issue を同時に始めても、別の機械で始めても重ならないようにする。
func randomSuffix() string {
	b := make([]byte, 4)
	rand.Read(b) // 失敗は返らない。乱数を得られなければ、Go がその場で止める
	return hex.EncodeToString(b)
}

// mkdir は、コンテナの中の利用者が書ける置き場を作る。
func (j *job) mkdir(dir string) error {
	if err := os.Mkdir(j.path(dir), 0o777); err != nil {
		return err
	}
	if os.Getuid() != 0 {
		return nil
	}
	uid, err := strconv.Atoi(j.uid)
	if err != nil {
		return err
	}
	return os.Chown(j.path(dir), uid, -1)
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
	verbose := false
	positional, err := parseArgs(args, 1, map[string]*bool{"--verbose": &verbose})
	if err != nil {
		return err
	}
	if len(positional) != 1 {
		return errUsage
	}
	j, err := a.openRun(positional[0])
	if err != nil {
		return err
	}
	j.verbose = verbose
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
	if j.pr, err = j.readPR(); err != nil {
		return err
	}
	if j.plan, err = readPlan(j.path("plan.json")); err != nil {
		return err
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}

	if j.pr != nil {
		fmt.Printf("%s の issue #%s のパッチを PR #%d に足します\n", j.repo, j.issue, j.pr.Number)
	} else {
		fmt.Printf("%s の issue #%s のパッチを PR にします\n", j.repo, j.issue)
	}
	if err := j.runStages([]stage{j.publishStage()}); err != nil {
		return err
	}
	j.report()
	return j.finishPR()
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
	if j.plan != nil && j.plan.Verify == "" {
		fmt.Println("検査: なし。動くことは確かめていません")
	}
	if denied := deniedTools(j.path("claude", "events.jsonl")); len(denied) > 0 {
		fmt.Printf("\n--- Claude が許可されず断られた操作（許可は stages/implement.sh で決める）\n%s\n\n", strings.Join(denied, "\n"))
	}
	if url := j.prURL(); url != "" {
		fmt.Printf("PR: %s\n", url)
	}
}
