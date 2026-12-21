package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNotesCopiesExactText(t *testing.T) {
	dir := t.TempDir()
	src := filepath.Join(dir, "source.txt")
	body := "Fixed reminders after restarting your phone.\n"
	os.WriteFile(src, []byte(body), 0o644)
	dests := []string{filepath.Join(dir, "github.txt"), filepath.Join(dir, "store", "default.txt")}
	if err := runNotes(append([]string{src}, dests...)); err != nil {
		t.Fatal(err)
	}
	for _, d := range dests {
		got, _ := os.ReadFile(d)
		if string(got) != body {
			t.Fatalf("%s = %q", d, got)
		}
	}
}

func TestValidateRejects(t *testing.T) {
	for _, n := range []string{"", " ", "Bug fixes and improvements", "fix(android): do something", "• chore: cleanup", strings.Repeat("x", 501), strings.Repeat("😀", 251)} {
		if _, err := validate(n); err == nil {
			t.Errorf("accepted %.30q", n)
		}
	}
}

func TestValidateAccepts500(t *testing.T) {
	got, err := validate(strings.Repeat("x", 500))
	if err != nil || len(strings.TrimSpace(got)) != 500 {
		t.Fatal(err)
	}
}
