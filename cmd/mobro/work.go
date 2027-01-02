package main

import (
	"fmt"
	"os"
)

// work は、取得を終えた実行を検査まで進める。クラウドの VM の中で mobro が呼ぶためのもので、
// GitHub の鍵を求めず、あっても使わない（ADR 0008）。
func (a *app) work(args []string) error {
	positional, err := parseArgs(args, 1, nil)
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
	j.dryRun = true
	if err := j.readyToWork(); err != nil {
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
	if err := j.readIssue(); err != nil {
		return err
	}
	// 始めたときに決まっていた方法を、あとから変わった repos/ より先に使う。
	if j.plan, err = readPlan(j.path("plan.json")); err != nil {
		return err
	}
	if j.plan == nil {
		if j.plan, err = readPlan(a.planPath(j.repo)); err != nil {
			return err
		}
	}
	if err := a.requireImage(os.Stdout); err != nil {
		return err
	}
	j.setVolumes()
	if j.plan != nil {
		if err := writeJSON(j.path("plan.json"), j.plan); err != nil {
			return err
		}
	}

	fmt.Printf("%s の issue #%s を、取得したところから進めます\n", j.repo, j.issue)
	j.printStart()
	if err := j.runStages(append([]stage{j.preflight()}, j.toVerify()...)); err != nil {
		return err
	}
	j.report()
	j.printNext()
	return nil
}

// readyToWork は、work で進めてよい実行でなければ、理由を返す。
func (j *job) readyToWork() error {
	if _, err := os.Stat(j.path("parent")); err == nil {
		return fmt.Errorf("続きから直す実行は、ここからは進められません: %s", j.runID)
	}
	if !j.succeeded("fetch") {
		return fmt.Errorf("コードと issue の取得が終わっていない実行です: %s", j.runID)
	}
	// 取得の次の工程は inspect か setup。途中まで動いた跡が残っていると、前の変更が混ざったり、
	// 試している途中の方法を、決まったものとして使ったりする。途中で落ちた工程は timings.tsv に
	// 残らないので、ログの有無で見る。
	for _, next := range []string{"inspect", "setup"} {
		if _, err := os.Stat(j.path("logs", next+".log")); err == nil {
			return fmt.Errorf("取得のあとの工程を、もう始めた実行です: %s", j.runID)
		}
	}
	return nil
}
