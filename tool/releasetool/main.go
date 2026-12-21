// releasetool validates release notes and maintains assets/release_history.json.
//
//	releasetool notes SOURCE [DEST...]
//	releasetool history [--check] [--version V --notes FILE]
package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"
)

const repositoryURL = "https://github.com/brandonp2412/MarketMonk"

var (
	versionPattern = regexp.MustCompile(`^v?(\d+)\.(\d+)\.(\d+)(?:\+\d+)?$`)
	commitPrefix   = regexp.MustCompile(`(?i)^(?:feat|fix|perf|refactor|style|test|docs|chore|ci|build|ui)(?:\([^)]+\))?:\s*`)
	skipCI         = regexp.MustCompile(`(?i)\s*\[skip ci\]\s*`)
	noise          = regexp.MustCompile(`(?i)^(?:Bump version|Release version|Merge |chore(?:\(|:)|ci(?:\(|:)|docs(?:\(|:)|test(?:\(|:)|style(?:\(|:)|build(?:\(|:)|refactor(?:\(|:)|Revert |Fix tests|Format |Update screenshots)`)
	conventional   = regexp.MustCompile(`(?i)^\s*(?:[-•]\s*)?(?:feat|fix|chore|ci|refactor|test|docs|build|perf|style)(?:\([^)]*\))?:`)
	placeholders   = map[string]bool{"bug fixes and improvements": true, "maintenance and internal changes": true, "release notes": true, "tbd": true, "todo": true}
)

func validate(text string) (string, error) {
	text = strings.TrimSpace(text)
	if text == "" || len(utf16.Encode([]rune(text))) > 500 {
		return "", errors.New("Write 1–500 characters of user-facing release notes.")
	}
	if placeholders[strings.ToLower(strings.Trim(text, " •.-"))] {
		return "", errors.New("Describe actual changes, not a placeholder.")
	}
	for _, line := range strings.Split(text, "\n") {
		if conventional.MatchString(line) {
			return "", errors.New("Rewrite commit subjects in plain English.")
		}
	}
	return text + "\n", nil
}

func runNotes(args []string) error {
	if len(args) < 1 {
		return errors.New("usage: releasetool notes SOURCE [DEST...]")
	}
	raw, err := os.ReadFile(args[0])
	if err != nil {
		return err
	}
	text, err := validate(string(raw))
	if err != nil {
		return err
	}
	for _, dest := range args[1:] {
		if err := os.MkdirAll(filepath.Dir(dest), 0o755); err != nil {
			return err
		}
		if err := os.WriteFile(dest, []byte(text), 0o644); err != nil {
			return err
		}
	}
	return nil
}

type entry struct {
	Version   string   `json:"version"`
	Date      string   `json:"date"`
	SourceURL string   `json:"sourceUrl"`
	Changes   []string `json:"changes"`
}

func root() (string, error) {
	out, err := exec.Command("git", "rev-parse", "--show-toplevel").Output()
	return strings.TrimSpace(string(out)), err
}

func git(dir string, args ...string) (string, error) {
	cmd := exec.Command("git", args...)
	cmd.Dir = dir
	out, err := cmd.Output()
	return strings.TrimSpace(string(out)), err
}

func versionKey(v string) ([3]int, error) {
	m := versionPattern.FindStringSubmatch(v)
	if m == nil {
		return [3]int{}, fmt.Errorf("Invalid release version: %s", v)
	}
	var k [3]int
	for i := range k {
		k[i], _ = strconv.Atoi(m[i+1])
	}
	return k, nil
}

func less(a, b [3]int) bool {
	for i := range a {
		if a[i] != b[i] {
			return a[i] < b[i]
		}
	}
	return false
}

func upperFirst(s string) string {
	r := []rune(s)
	r[0] = []rune(strings.ToUpper(string(r[0])))[0]
	return string(r)
}

func notesBetween(dir, start, end string) ([]string, error) {
	rng := end
	if start != "" {
		rng = start + ".." + end
	}
	log, err := git(dir, "log", "--no-merges", "--format=%s", rng)
	if err != nil {
		return nil, err
	}
	var cleaned []string
	for _, subject := range strings.Split(log, "\n") {
		if noise.MatchString(subject) {
			continue
		}
		subject = commitPrefix.ReplaceAllString(subject, "")
		subject = strings.TrimSpace(skipCI.ReplaceAllString(subject, ""))
		if subject != "" {
			cleaned = append(cleaned, upperFirst(subject))
		}
	}
	counts := map[string]int{}
	for _, c := range cleaned {
		counts[c]++
	}
	seen := map[string]bool{}
	var notes []string
	for _, c := range cleaned {
		if seen[c] {
			continue
		}
		seen[c] = true
		if counts[c] > 1 {
			c = fmt.Sprintf("%s (%d commits)", c, counts[c])
		}
		notes = append(notes, c)
	}
	if len(notes) == 0 {
		return []string{"Bug fixes and improvements"}, nil
	}
	if len(notes) > 12 {
		notes = notes[:12]
	}
	return notes, nil
}

func sourceURL(previous, ref string) string {
	if previous != "" {
		return fmt.Sprintf("%s/compare/%s...%s", repositoryURL, previous, ref)
	}
	return fmt.Sprintf("%s/tree/%s", repositoryURL, ref)
}

func buildHistory(dir, output, candidate, notes string) ([]entry, error) {
	entries := map[string]entry{}
	if raw, err := os.ReadFile(output); err == nil {
		var current []entry
		if err := json.Unmarshal(raw, &current); err != nil {
			return nil, err
		}
		for _, e := range current {
			entries[e.Version] = e
		}
	}
	refs, err := git(dir, "for-each-ref", "--format=%(refname:short)\t%(creatordate:short)", "refs/tags")
	if err != nil {
		return nil, err
	}
	type tag struct{ ref, date string }
	tags := map[string]tag{}
	for _, line := range strings.Split(refs, "\n") {
		ref, date, ok := strings.Cut(line, "\t")
		if ok && versionPattern.MatchString(ref) {
			tags[strings.TrimPrefix(ref, "v")] = tag{ref, date}
		}
	}
	var ordered []string
	for v := range tags {
		ordered = append(ordered, v)
	}
	sort.Slice(ordered, func(i, j int) bool {
		a, _ := versionKey(ordered[i])
		b, _ := versionKey(ordered[j])
		return less(a, b)
	})
	previous := ""
	for _, v := range ordered {
		t := tags[v]
		if _, ok := entries[v]; !ok {
			changes, err := notesBetween(dir, previous, t.ref)
			if err != nil {
				return nil, err
			}
			entries[v] = entry{v, t.date, sourceURL(previous, t.ref), changes}
		}
		previous = t.ref
	}
	if candidate != "" {
		if notes == "" {
			return nil, errors.New("Handwritten release notes are required for a new release")
		}
		ck, err := versionKey(candidate)
		if err != nil {
			return nil, err
		}
		if len(ordered) > 0 {
			latest, _ := versionKey(ordered[len(ordered)-1])
			if !less(latest, ck) {
				return nil, errors.New("Candidate must be newer than the latest tagged release")
			}
		}
		entries[candidate] = entry{candidate, time.Now().UTC().Format("2006-01-02"), sourceURL(previous, "v"+candidate), []string{strings.TrimSpace(notes)}}
	}
	out := make([]entry, 0, len(entries))
	for _, e := range entries {
		out = append(out, e)
	}
	sort.Slice(out, func(i, j int) bool {
		a, _ := versionKey(out[i].Version)
		b, _ := versionKey(out[j].Version)
		return less(b, a)
	})
	return out, nil
}

func runHistory(args []string) error {
	fs := flag.NewFlagSet("history", flag.ContinueOnError)
	check := fs.Bool("check", false, "fail if the history file is out of date")
	version := fs.String("version", "", "prepare history for a version about to be tagged")
	notesPath := fs.String("notes", "", "handwritten release notes for the candidate version")
	if err := fs.Parse(args); err != nil {
		return err
	}
	dir, err := root()
	if err != nil {
		return err
	}
	output := filepath.Join(dir, "assets", "release_history.json")
	notes := ""
	if *notesPath != "" {
		raw, err := os.ReadFile(*notesPath)
		if err != nil {
			return err
		}
		notes = string(raw)
	}
	history, err := buildHistory(dir, output, *version, notes)
	if err != nil {
		return err
	}
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	enc.SetIndent("", "  ")
	if err := enc.Encode(history); err != nil {
		return err
	}
	if *check {
		existing, err := os.ReadFile(output)
		if err != nil || !bytes.Equal(existing, buf.Bytes()) {
			return errors.New("Release history is out of date; run: go run ./tool/releasetool history")
		}
		return nil
	}
	if err := os.WriteFile(output, buf.Bytes(), 0o644); err != nil {
		return err
	}
	fmt.Println("Updated", output)
	return nil
}

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: releasetool notes|history ...")
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "notes":
		err = runNotes(os.Args[2:])
	case "history":
		err = runHistory(os.Args[2:])
	default:
		err = fmt.Errorf("unknown command %q", os.Args[1])
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "Release notes:", err)
		os.Exit(1)
	}
}
