package main

import (
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// 秘密の名前。子プロセスの環境には、渡すと決めた工程でしか入れない。
// 後の 2 つは .env には書かないが、手元のシェルにあると、issue を読むチャットに渡ってしまう。
var secretNames = []string{
	"CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_API_KEY",
	"MOBRO_GITHUB_READ_TOKEN", "MOBRO_GITHUB_WRITE_TOKEN",
	"GH_TOKEN", "GITHUB_TOKEN",
}

var (
	ownerPattern = regexp.MustCompile(`^[A-Za-z0-9-]*$`)
	repoPattern  = regexp.MustCompile(`^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$`)
	envPattern   = regexp.MustCompile(`^(?:export[ \t]+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$`)
)

// config は .env の中身。環境変数には入れず、値としてだけ持つ。
type config struct {
	oauthToken, apiKey    string
	readToken, writeToken string
	owner                 string
}

func loadConfig(root string) (*config, error) {
	b, err := os.ReadFile(filepath.Join(root, ".env"))
	if errors.Is(err, os.ErrNotExist) {
		return nil, errors.New(".env がありません。.env.example を写して値を入れてください")
	}
	if err != nil {
		return nil, err
	}
	env, err := parseEnv(string(b))
	if err != nil {
		return nil, err
	}
	cfg := &config{
		oauthToken: env["CLAUDE_CODE_OAUTH_TOKEN"], apiKey: env["ANTHROPIC_API_KEY"],
		readToken: env["MOBRO_GITHUB_READ_TOKEN"], writeToken: env["MOBRO_GITHUB_WRITE_TOKEN"],
		owner: env["MOBRO_OWNER"],
	}
	// 黙って無視すると、違う検査で通ったことになる。
	if env["MOBRO_SETUP_CMD"]+env["MOBRO_VERIFY_CMD"] != "" {
		return nil, errors.New(".env の MOBRO_SETUP_CMD と MOBRO_VERIFY_CMD は使わなくなりました。消してください。準備と検査の方法は、対象ごとに調べて repos/ に残します")
	}
	return cfg, nil
}

// parseEnv は「名前=値」の行を読む。シェルでは展開される書き方は、黙って違う値に
// しないよう誤りにする。誤りの文には、鍵かもしれない値を載せない。
func parseEnv(text string) (map[string]string, error) {
	env := map[string]string{}
	for i, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		m := envPattern.FindStringSubmatch(line)
		if m == nil {
			return nil, fmt.Errorf(".env の %d 行目が「名前=値」の形ではありません", i+1)
		}
		value, ok := parseEnvValue(m[2])
		if !ok {
			return nil, fmt.Errorf(".env の %d 行目（%s）の値が読めません。記号や空白を含む値は '...' で囲んでください", i+1, m[1])
		}
		env[m[1]] = value
	}
	return env, nil
}

func parseEnvValue(s string) (string, bool) {
	if s == "" || strings.HasPrefix(s, " ") || strings.HasPrefix(s, "\t") {
		// 「名前= # 説明」は空の値。それ以外の空白始まりは誤り。
		rest := strings.TrimSpace(s)
		return "", rest == "" || strings.HasPrefix(rest, "#")
	}
	value, rest := s, ""
	if quote := s[0]; quote == '\'' || quote == '"' {
		end := strings.IndexByte(s[1:], quote)
		if end < 0 {
			return "", false
		}
		value, rest = s[1:1+end], s[2+end:]
		if quote == '"' && strings.ContainsAny(value, "$`\\") {
			return "", false
		}
	} else {
		if i := strings.IndexAny(s, " \t"); i >= 0 {
			value, rest = s[:i], s[i:]
		}
		if strings.ContainsAny(value, "$`\\'\"&|;<>()*?[]{}~") {
			return "", false
		}
	}
	comment := strings.TrimLeft(rest, " \t")
	return value, rest == "" || (comment != rest && (comment == "" || comment[0] == '#'))
}

// checkOwner は、鍵を入れ間違えていても画面に出ないよう、値を載せない。
func (c *config) checkOwner() error {
	if !ownerPattern.MatchString(c.owner) {
		return errors.New(".env の MOBRO_OWNER が GitHub のユーザー名か組織名の形ではありません")
	}
	return nil
}

// resolveRepo は名前だけなら MOBRO_OWNER を補う。
func (c *config) resolveRepo(target string) (string, error) {
	if err := c.checkOwner(); err != nil {
		return "", err
	}
	repo := target
	if !strings.Contains(target, "/") {
		if c.owner == "" {
			return "", errors.New("所有者がありません。<owner>/<repo> で渡すか .env の MOBRO_OWNER を設定してください")
		}
		repo = c.owner + "/" + target
	}
	if !repoPattern.MatchString(repo) {
		return "", fmt.Errorf("リポジトリ名が正しくありません: %s", repo)
	}
	return repo, nil
}

// secret はコンテナに渡す秘密 1 つ。
type secret struct{ name, value string }

func ghToken(value string) *secret { return &secret{"GH_TOKEN", value} }

func (c *config) claudeKey() (*secret, error) {
	switch {
	case c.oauthToken != "" && c.apiKey != "":
		return nil, errors.New("CLAUDE_CODE_OAUTH_TOKEN と ANTHROPIC_API_KEY は片方だけにしてください")
	case c.oauthToken != "":
		return &secret{"CLAUDE_CODE_OAUTH_TOKEN", c.oauthToken}, nil
	case c.apiKey != "":
		return &secret{"ANTHROPIC_API_KEY", c.apiKey}, nil
	default:
		return nil, errors.New(".env に CLAUDE_CODE_OAUTH_TOKEN か ANTHROPIC_API_KEY が必要です")
	}
}
