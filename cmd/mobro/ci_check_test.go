package main

import (
	"fmt"
	"testing"
)

// CI が落ちることを確かめるための一時的なファイル。次のコミットで消す。
func TestCIFails(t *testing.T) {
	fmt.Printf("%d\n", "vet が落ちる")
	t.Fatal("わざと落とす")
}
