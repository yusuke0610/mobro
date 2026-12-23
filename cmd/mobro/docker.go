package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
)

// ensureDocker は、flake の環境で専用の VM が止まっていれば起動する（ADR 0004）。
// それ以外では、使う人が用意した docker をそのまま使う。
func (a *app) ensureDocker(out io.Writer) error {
	if err := need("docker"); err != nil {
		return err
	}
	if runCommand(command(nil, "docker", "info")) == 0 {
		return nil
	}
	profile := os.Getenv("MOBRO_COLIMA_PROFILE")
	if profile == "" {
		return errors.New("docker に繋がりません。direnv allow か nix develop で環境に入るか、docker を起動してください")
	}
	if err := need("colima"); err != nil {
		return err
	}
	// VM に見えるのはホームの下だけ。外にあると、マウントが黙って空になる。
	if !strings.HasPrefix(a.root, os.Getenv("HOME")+"/") {
		return fmt.Errorf("mobro はホームディレクトリの下に置いてください: %s", a.root)
	}
	fmt.Fprintln(out, "docker の VM を起動します（初回は数分かかります）")
	code := runVisible(out, "colima", "start", "--profile", profile, "--activate=false",
		"--cpus", envOr("MOBRO_VM_CPUS", "4"), "--memory", envOr("MOBRO_VM_MEMORY", "8"))
	if code != 0 {
		return errors.New("docker の VM を起動できませんでした")
	}
	return nil
}

func envOr(name, fallback string) string {
	if v := os.Getenv(name); v != "" {
		return v
	}
	return fallback
}

func (a *app) requireImage(out io.Writer) error {
	if err := a.ensureDocker(out); err != nil {
		return err
	}
	if runCommand(command(nil, "docker", "image", "inspect", a.image)) != 0 {
		return fmt.Errorf("イメージ %s がありません。%s build を実行してください", a.image, a.self)
	}
	return nil
}

func (a *app) build() error {
	if err := a.ensureDocker(os.Stdout); err != nil {
		return err
	}
	if code := runVisible(os.Stdout, "docker", "build", "--build-arg", "MOBRO_UID="+a.uid, "-t", a.image, a.root); code != 0 {
		return exitError(code)
	}
	return nil
}

// container は 1 工程を使い捨てのコンテナで動かす。どの工程にも同じ制限を掛け、
// 追加の引数はマウントと環境変数だけにする（ADR 0002）。
// 秘密の値は「-e 名前」だけで渡す。値を書くと ps に見える。
func (j *job) container(script string, s *secret, extra []string, stdout, stderr io.Writer) int {
	if interrupted() {
		return 130
	}
	args := []string{
		"run", "--rm", "--init",
		"--name", "mobro-" + j.runID + "-" + script,
		"--user", j.uid,
		"--cap-drop", "ALL",
		"--security-opt", "no-new-privileges",
		"--pids-limit", "4096",
		"-v", j.root + "/stages:/mobro/stages:ro",
		"-v", j.root + "/prompts:/mobro/prompts:ro",
		"-e", "REPO=" + j.repo, "-e", "ISSUE=" + j.issue, "-e", "RUN_ID=" + j.runID,
	}
	if j.pr != nil {
		args = append(args, "-e", fmt.Sprintf("PR_NUMBER=%d", j.pr.Number), "-e", "PR_BRANCH="+j.pr.Branch)
	}
	if s != nil {
		args = append(args, "-e", s.name)
	}
	args = append(args, extra...)
	args = append(args, j.image, "bash", "/mobro/stages/"+script+".sh")
	cmd := command(s, "docker", args...)
	cmd.Stdout, cmd.Stderr = stdout, stderr
	return runCommand(cmd)
}
