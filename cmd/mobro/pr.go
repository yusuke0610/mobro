package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"regexp"
	"strconv"
	"strings"
)

var prBranchPattern = regexp.MustCompile(`^mobro/issue-[A-Za-z0-9._-]+$`)

// pullRequest は、実行を反映した PR か、続きの実行をこれから反映する PR。
type pullRequest struct {
	Number int    `json:"number"`
	Branch string `json:"branch"`
}

// readPR は記録した PR を読む。PR と関わりのない実行では nil を返す。
func (j *job) readPR() (*pullRequest, error) {
	path := j.path("pr.json")
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	var pr pullRequest
	if err == nil {
		err = json.Unmarshal(b, &pr)
	}
	if err != nil || pr.Number <= 0 || !prBranchPattern.MatchString(pr.Branch) {
		return nil, fmt.Errorf("PR の記録が読めません: %s", path)
	}
	return &pr, nil
}

func (j *job) writePR(pr *pullRequest) error {
	b, err := json.Marshal(pr)
	if err != nil {
		return err
	}
	return os.WriteFile(j.path("pr.json"), append(b, '\n'), 0o666)
}

// recordPR は、作った PR を、あとで続きから直せるように残す。続きの実行では、もう残してある。
func (j *job) recordPR() error {
	if j.pr != nil {
		return nil
	}
	number, err := strconv.Atoi(strings.TrimPrefix(j.prURL(), "https://github.com/"+j.repo+"/pull/"))
	if err != nil {
		return fmt.Errorf("PR は作りましたが、番号を読み取れず、続きから直せません: %s", j.path("logs", "publish.log"))
	}
	return j.writePR(&pullRequest{Number: number, Branch: "mobro/issue-" + j.issue + "-" + j.runID})
}

// prURL は publish の最後の行を返す。そこに PR の URL が出る。
func (j *job) prURL() string {
	b, _ := os.ReadFile(j.path("logs", "publish.log"))
	lines := strings.Split(strings.TrimSuffix(string(b), "\n"), "\n")
	return string(plain([]byte(lines[len(lines)-1])))
}
