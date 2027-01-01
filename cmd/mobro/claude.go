package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unicode"
)

// event は Claude Code の stream-json のうち、画面に使うところ。
type event struct {
	Type    string `json:"type"`
	Message struct {
		Content json.RawMessage `json:"content"` // 文字列のこともある
	} `json:"message"`
	Denials []struct {
		Tool  string         `json:"tool_name"`
		Input map[string]any `json:"tool_input"`
	} `json:"permission_denials"`
}

type content struct {
	Type  string         `json:"type"`
	Text  string         `json:"text"`
	Name  string         `json:"name"`
	Input map[string]any `json:"input"`
}

// printProgress はイベント 1 行から、発言と使った道具だけを出す。
func printProgress(line []byte) {
	for _, s := range progress(line) {
		fmt.Println(s)
	}
}

func progress(line []byte) []string {
	var e event
	if json.Unmarshal(line, &e) != nil || e.Type != "assistant" {
		return nil
	}
	var contents []content
	if json.Unmarshal(e.Message.Content, &contents) != nil {
		return nil
	}
	var out []string
	for _, c := range contents {
		switch c.Type {
		case "text":
			out = append(out, "    Claude: "+oneLine(c.Text))
		case "tool_use":
			if c.Name == "StructuredOutput" { // inspect が答えを返すだけのもの
				continue
			}
			detail := strings.ReplaceAll(firstInput(c.Input, "command", "file_path", "pattern"), "/tree/", "")
			out = append(out, "    - "+oneLine(c.Name+" "+detail))
		}
	}
	return out
}

// deniedTools は、Claude が許可されず断られた操作を 1 行ずつ返す。
func deniedTools(path string) []string {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil
	}
	var out []string
	for line := range strings.Lines(string(b)) {
		var e event
		if json.Unmarshal([]byte(line), &e) != nil || e.Type != "result" {
			continue
		}
		for _, d := range e.Denials {
			out = append(out, "- "+oneLine(d.Tool+" "+firstInput(d.Input, "command", "file_path")))
		}
	}
	return out
}

func firstInput(input map[string]any, names ...string) string {
	for _, name := range names {
		switch v := input[name].(type) {
		case nil:
		case string:
			return v
		default:
			b, _ := json.Marshal(v)
			return string(b)
		}
	}
	return ""
}

// oneLine は、短い 1 行に縮める。
func oneLine(s string) string {
	return truncate(flat(s), 100, "…")
}

// flat は 1 行にする。中身は信用できないので、端末を操作する制御文字は空白にする。
func flat(s string) string {
	var out strings.Builder
	inControl := false
	for _, r := range s {
		if unicode.IsControl(r) {
			if !inControl {
				out.WriteByte(' ')
			}
			inControl = true
			continue
		}
		inControl = false
		out.WriteRune(r)
	}
	return out.String()
}

func truncate(s string, limit int, suffix string) string {
	if r := []rune(s); len(r) > limit {
		return string(r[:limit]) + suffix
	}
	return s
}

// noDevHooks は、mobro が開いた Claude で、mobro の開発用のフック（.claude/hooks/）を止める。
// チャットは mobro のフォルダで開き、implement は対象の設定を読むので、対象が mobro なら動いてしまう。
const noDevHooks = "MOBRO_SESSION=1"

// chat はホストの Claude Code を mobro の案内役として開く。.env の鍵は渡さない。PR を作る
// publish は必ず確認を求める。issue の文に誘導されても届かないよう、道具と MCP を絞る。
func (a *app) chat() error {
	claude, err := exec.LookPath("claude")
	if err != nil {
		return errors.New("チャットには Claude Code が要ります。https://claude.com/claude-code から入れてください")
	}
	cfg, err := loadConfig(a.root)
	if err != nil {
		return err
	}
	if err := cfg.checkOwner(); err != nil {
		return err
	}
	prompt, err := os.ReadFile(filepath.Join(a.root, "prompts", "chat.md"))
	if err != nil {
		return err
	}
	owner := cfg.owner
	if owner == "" {
		owner = "未設定"
	}
	fmt.Println("mobro のチャットを開きます。例: 「etoki の issue を見せて」「605 をやって」。終わるときは /exit")
	if err := os.Chdir(a.root); err != nil {
		return err
	}
	return syscall.Exec(claude, []string{
		"claude",
		"--tools", "Bash,Read,Glob,Grep",
		"--permission-mode", "manual",
		"--strict-mcp-config",
		"--settings", filepath.Join(a.root, "prompts", "chat-settings.json"),
		"--append-system-prompt", strings.TrimRight(strings.ReplaceAll(string(prompt), "{{OWNER}}", owner), "\n"),
	}, append(cleanEnv(), noDevHooks))
}
