package main

import (
	"io"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
)

func TestParseEnv(t *testing.T) {
	env, err := parseEnv(strings.Join([]string{
		"# 説明", "", "PLAIN=abc-_./:=1", "EMPTY=", "EMPTY_WITH_COMMENT= # 空",
		"SINGLE='make test && $x'", `DOUBLE="make test lint"`, "COMMENT=abc # 説明",
		"HASH=abc#def", "export EXPORTED=1", "CR=abc\r", "TWICE=1", "TWICE=2",
	}, "\n"))
	if err != nil {
		t.Fatal(err)
	}
	want := map[string]string{
		"PLAIN": "abc-_./:=1", "EMPTY": "", "EMPTY_WITH_COMMENT": "",
		"SINGLE": "make test && $x", "DOUBLE": "make test lint", "COMMENT": "abc",
		"HASH": "abc#def", "EXPORTED": "1", "CR": "abc", "TWICE": "2",
	}
	for name, value := range want {
		if env[name] != value {
			t.Errorf("%s = %q, want %q", name, env[name], value)
		}
	}
	if len(env) != len(want) {
		t.Errorf("env = %v, want %d 件", env, len(want))
	}
}

// シェルなら展開される書き方と、閉じていない引用符は、違う値にせず断る。
func TestParseEnvRejects(t *testing.T) {
	for _, line := range []string{
		"A=SECRET$HOME", `A="SECRET$HOME"`, "A=SECRET`id`", "A=SECRET two", "A= SECRET",
		"A='SECRET", "A='SECRET'x", "SECRET", "A=SECRET;id",
	} {
		_, err := parseEnv(line)
		if err == nil {
			t.Errorf("parseEnv(%q) は誤りになるはず", line)
		} else if strings.Contains(err.Error(), "SECRET") {
			t.Errorf("parseEnv(%q) の誤りに値が載った: %v", line, err)
		}
	}
}

func TestProgress(t *testing.T) {
	long := strings.Repeat("あ", 101)
	cases := map[string][]string{
		`{"type":"assistant","message":{"content":[{"type":"text","text":"a\n\u001b[2Jb"},{"type":"tool_use","name":"Read","input":{"file_path":"/tree/x.go"}}]}}`: {"    Claude: a [2Jb", "    - Read x.go"},
		`{"type":"assistant","message":{"content":[{"type":"text","text":"` + long + `"}]}}`:                                                                       {"    Claude: " + strings.Repeat("あ", 100) + "…"},
		`{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Skill","input":{"skill":"mutate"}},{"type":"thinking"}]}}`:                           {"    - Skill "},
		`{"type":"assistant","message":{"content":"文字列"}}`:                                                                                                         nil,
		`{"type":"user","message":{"content":[{"type":"text","text":"x"}]}}`:                                                                                       nil,
		`JSON ではない`: nil,
	}
	for line, want := range cases {
		if got := progress([]byte(line)); !slices.Equal(got, want) {
			t.Errorf("progress(%s) = %q, want %q", line, got, want)
		}
	}
}

func TestReadPlan(t *testing.T) {
	path := filepath.Join(t.TempDir(), "plan.json")
	if p, err := readPlan(path); p != nil || err != nil {
		t.Errorf("無いとき = %v, %v", p, err)
	}
	cases := map[string]bool{
		`{"tools":["nodejs_22","php84Packages.composer","dotnet-sdk_8"],"setup":"a && b","verify":"","notes":"x\ny"}`: true,
		`{"tools":["a b"]}`:       false,
		`{"tools":["(x)"]}`:       false,
		`{"tools":["${x}"]}`:      false,
		`{"tools":[""]}`:          false,
		`{"setup":"a\nb"}`:        false,
		`{"verify":"a\u001b[2J"}`: false,
		`JSON ではない`:               false,
	}
	for text, ok := range cases {
		if err := os.WriteFile(path, []byte(text), 0o666); err != nil {
			t.Fatal(err)
		}
		if _, err := readPlan(path); (err == nil) != ok {
			t.Errorf("readPlan(%s) = %v", text, err)
		}
	}
}

func TestWriteJSON(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "someone")
	path := filepath.Join(dir, "thing.json")
	if err := writeJSON(path, &plan{Verify: "old"}); err != nil {
		t.Fatal(err)
	}
	old, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}

	// 置き換える前に開いた実行には、元の中身が最後まで見える。
	reader, err := os.Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()
	if err := writeJSON(path, &plan{Verify: "new"}); err != nil {
		t.Fatal(err)
	}
	if got, err := io.ReadAll(reader); err != nil || string(got) != string(old) {
		t.Errorf("開いていたファイルが変わった: %q, %v", got, err)
	}

	// 書けなかったときは、前のものを残す。
	if err := writeJSON(path, func() {}); err == nil {
		t.Error("JSON にできないのに、失敗を返さない")
	}
	if p, err := readPlan(path); err != nil || p == nil || p.Verify != "new" {
		t.Errorf("書けなかったあと = %v, %v", p, err)
	}

	// コンテナの中の利用者も読めるよう、ふつうに作ったファイルと同じ権限にする。
	plain := filepath.Join(t.TempDir(), "plain")
	if err := os.WriteFile(plain, nil, 0o666); err != nil {
		t.Fatal(err)
	}
	want, err := os.Stat(plain)
	if err != nil {
		t.Fatal(err)
	}
	got, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if got.Mode() != want.Mode() {
		t.Errorf("権限 = %v, want %v", got.Mode(), want.Mode())
	}

	if entries, err := os.ReadDir(dir); err != nil || len(entries) != 1 {
		t.Errorf("一時ファイルが残った: %v, %v", entries, err)
	}
}

func TestPlain(t *testing.T) {
	if got := string(plain([]byte("あ\x1b[2J\tb\r\n\x00\x7f"))); got != "あ[2J\tb\n" {
		t.Errorf("plain = %q", got)
	}
}

func TestNewRunDir(t *testing.T) {
	runs, prefix := t.TempDir(), "20270101-022830-thing-12"
	suffixes := []string{"aaaaaaaa", "aaaaaaaa", "bbbbbbbb"}
	next := func() string {
		s := suffixes[0]
		suffixes = suffixes[1:]
		return s
	}
	for _, want := range []string{prefix + "-aaaaaaaa", prefix + "-bbbbbbbb"} {
		if got, err := newRunDir(runs, prefix, next); err != nil || got != want {
			t.Errorf("newRunDir = %q, %v; want %q", got, err, want)
		}
	}
	// 名前の重なりでない失敗は、作り直さずに返す。
	if _, err := newRunDir(filepath.Join(runs, "none"), prefix, randomSuffix); err == nil {
		t.Error("置き場を作れないのに、失敗を返さない")
	}
}

func TestRandomSuffix(t *testing.T) {
	a, b := randomSuffix(), randomSuffix()
	if len(a) != 8 || a == b {
		t.Errorf("randomSuffix = %q, %q", a, b)
	}
	for _, id := range []string{"20270101-022830-thing-12", "20270101-022830-thing-12-" + a} { // 前の形の記録も使える
		if !runIDPattern.MatchString(id) {
			t.Errorf("実行ID として受け取れない: %s", id)
		}
	}
}
