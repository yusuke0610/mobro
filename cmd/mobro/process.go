package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"slices"
	"strings"
	"sync"
	"syscall"
	"unsafe"
)

// 動いている子プロセスと、受け取ったシグナル。
var running struct {
	sync.Mutex
	child       *os.Process
	interrupted bool
}

var errInterrupted = errors.New("中断しました")

// watchSignals は、中断されたら子の終了を待ってから終わるようにする。先に終わると、
// コンテナだけが動き続ける。端末の Ctrl+C は子にも直接届くので、送り直さない。
func watchSignals() {
	signals := make(chan os.Signal, 1)
	signal.Notify(signals, syscall.SIGINT, syscall.SIGTERM, syscall.SIGHUP)
	go func() {
		for s := range signals {
			running.Lock()
			running.interrupted = true
			if running.child == nil {
				os.Exit(130)
			}
			if s != syscall.SIGINT {
				_ = running.child.Signal(s)
			}
			running.Unlock()
		}
	}()
}

func interrupted() bool {
	running.Lock()
	defer running.Unlock()
	return running.interrupted
}

// runCommand は終了コードを返す。起動できなければ理由を stderr に書いて 127 を返す。
func runCommand(cmd *exec.Cmd) int {
	running.Lock()
	err := cmd.Start()
	if err == nil {
		running.child = cmd.Process
	}
	running.Unlock()
	if err == nil {
		err = cmd.Wait()
		running.Lock()
		running.child = nil
		running.Unlock()
	} else {
		if cmd.Stderr != nil {
			fmt.Fprintln(cmd.Stderr, err)
		}
		return 127
	}
	var exit *exec.ExitError
	switch {
	case err == nil:
		return 0
	case errors.As(err, &exit):
		if status, ok := exit.Sys().(syscall.WaitStatus); ok && status.Signaled() {
			return 128 + int(status.Signal())
		}
		return exit.ExitCode()
	default: // 出力を書けなかった
		if cmd.Stderr != nil {
			fmt.Fprintln(cmd.Stderr, err)
		}
		return 1
	}
}

// command は、秘密を除いた環境で動かすコマンドを作る。渡す秘密は extra だけ。
func command(extra *secret, name string, args ...string) *exec.Cmd {
	cmd := exec.Command(name, args...)
	cmd.Env = cleanEnv()
	if extra != nil {
		cmd.Env = append(cmd.Env, extra.name+"="+extra.value)
	}
	return cmd
}

func cleanEnv() []string {
	return slices.DeleteFunc(os.Environ(), func(kv string) bool {
		name, _, _ := strings.Cut(kv, "=")
		return slices.Contains(secretNames, name)
	})
}

func need(name string) error {
	if _, err := exec.LookPath(name); err != nil {
		return fmt.Errorf("%s が見つかりません", name)
	}
	return nil
}

func isTerminal(f *os.File) bool {
	var size [4]uint16
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, f.Fd(), syscall.TIOCGWINSZ, uintptr(unsafe.Pointer(&size)))
	return errno == 0
}

// 使う人に見せるコマンド（ビルドや VM の起動）を動かす。
func runVisible(out io.Writer, name string, args ...string) int {
	cmd := command(nil, name, args...)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = os.Stdin, out, os.Stderr
	return runCommand(cmd)
}
