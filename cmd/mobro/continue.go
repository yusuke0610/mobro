package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var sessionPattern = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

// continueRun は、前の実行の会話と変更を引き継いで、頼まれた直しをする。前の実行の
// 記録は変えず、新しい実行として残す。PR は作らず、足しもしない。
func (a *app) continueRun(args []string) error {
	j := &job{app: a, dryRun: true}
	positional, err := parseArgs(args, 2, map[string]*bool{"--verbose": &j.verbose})
	if err != nil {
		return err
	}
	if len(positional) != 2 {
		return errUsage
	}
	request := strings.TrimSpace(positional[1])
	if request == "" {
		return errors.New("直してほしいことが空です")
	}
	parent, err := a.openRun(positional[0])
	if err != nil {
		return err
	}
	if j.pr, err = parent.readPR(); err != nil {
		return err
	}
	j.fromPR = parent.succeeded("publish")
	if j.fromPR && j.pr == nil {
		return fmt.Errorf("PR の番号が記録に無い実行です。続きから直せません: %s", parent.runID)
	}
	if !parent.succeeded("patch") {
		return fmt.Errorf("変更ができていない実行です。run からやり直してください: %s", parent.runID)
	}
	session, err := parent.sessionID()
	if err != nil {
		return err
	}

	if err := need("docker"); err != nil {
		return err
	}
	if j.cfg, err = loadConfig(a.root); err != nil {
		return err
	}
	if j.claude, err = j.cfg.claudeKey(); err != nil {
		return err
	}
	if j.cfg.readToken == "" {
		return errors.New(".env に MOBRO_GITHUB_READ_TOKEN が必要です")
	}
	if err := parent.readIssue(); err != nil {
		return err
	}
	j.repo, j.issue = parent.repo, parent.issue
	j.parent, j.resumeID = parent, session
	if j.plan, err = readPlan(a.planPath(j.repo)); err != nil {
		return err
	}
	if j.plan == nil { // 前の実行で決まらなかったなら、また試さずに同じ方法で進める
		if j.plan, err = readPlan(parent.path("plan.json")); err != nil {
			return err
		}
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}
	if err := j.prepare(j.issue); err != nil {
		return err
	}
	if err := j.inherit(request); err != nil {
		return err
	}

	fmt.Printf("%s の issue #%s を、%s の続きから直します\n", j.repo, j.issue, parent.runID)
	j.printStart()
	stages := []stage{j.preflight()}
	if j.fromPR {
		stages = append(stages, j.fetch())
	}
	if j.plan == nil {
		stages = append(stages, j.inspect("", true))
	}
	stages = append(stages, j.setup(), j.implement(), j.patch(), j.verify())
	if err := j.runStages(stages); err != nil {
		return err
	}
	j.report()
	j.printNext()
	return nil
}

// inherit は、元のコミットと issue を前の実行から写し、依頼と前の実行の ID を残す。
// 元のコミットは変えない。変えると、前のパッチが当たらないことがある。PR にした実行の
// 続きでは写さず、fetch で PR の今の状態を取る。PR に足された変更を消さないため。
func (j *job) inherit(request string) error {
	if !j.fromPR {
		if err := os.CopyFS(j.path("input"), os.DirFS(j.parent.path("input"))); err != nil {
			return err
		}
	}
	if j.pr != nil {
		if err := writeJSON(j.path("pr.json"), j.pr); err != nil {
			return err
		}
	}
	if err := os.Mkdir(j.path("request"), 0o777); err != nil {
		return err
	}
	if err := os.WriteFile(j.path("request", "request.md"), []byte(request+"\n"), 0o666); err != nil {
		return err
	}
	return os.WriteFile(j.path("parent"), []byte(j.parent.runID+"\n"), 0o666)
}

// sessionID は、残した会話の ID を返す。
func (j *job) sessionID() (string, error) {
	missing := fmt.Errorf("会話の記録が無い実行です。run からやり直してください: %s", j.runID)
	if _, err := os.Stat(j.path("claude", "session.jsonl")); err != nil {
		return "", missing
	}
	b, err := os.ReadFile(j.path("claude", "events.jsonl"))
	if err != nil {
		return "", missing
	}
	id := ""
	for line := range strings.Lines(string(b)) {
		var e struct {
			SessionID string `json:"session_id"`
		}
		if json.Unmarshal([]byte(line), &e) == nil && e.SessionID != "" {
			id = e.SessionID
		}
	}
	// パスの一部になるので、形を確かめる。
	if !sessionPattern.MatchString(id) {
		return "", missing
	}
	return id, nil
}

// openRun は、記録のある実行を開く。
func (a *app) openRun(runID string) (*job, error) {
	if !runIDPattern.MatchString(runID) {
		return nil, fmt.Errorf("実行ID が正しくありません: %s", runID)
	}
	j := &job{app: a, runID: runID, dir: filepath.Join(a.root, "runs", runID)}
	if info, err := os.Stat(j.dir); err != nil || !info.IsDir() {
		return nil, fmt.Errorf("実行の記録がありません: %s", j.dir)
	}
	return j, nil
}
