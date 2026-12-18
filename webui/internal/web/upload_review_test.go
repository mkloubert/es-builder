// EmuStation Builder
// Copyright (C) 2026  Marcel Joachim Kloubert
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU Affero General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU Affero General Public License for more details.
//
// You should have received a copy of the GNU Affero General Public License
// along with this program.  If not, see <http://www.gnu.org/licenses/>.

package web

import (
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"testing"

	"emulationstation/webui/internal/roms"
)

// selectOf <b> <name> : returns the select element (with its options) named name.
func selectOf(t *testing.T, b, name string) string {
	t.Helper()
	m := regexp.MustCompile(`(?s)<select[^>]*name="` + regexp.QuoteMeta(name) + `".*?</select>`).FindString(b)
	if m == "" {
		t.Fatalf("select %q missing", name)
	}
	return m
}

func TestReviewAsksForSystemWhenManyCandidates(t *testing.T) {
	e := newEnv(t)
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "A.sfc", Candidates: []string{"snes"}},
		{Name: "Game.bin", Candidates: []string{"psx", "megadrive"}},
	}}
	b := e.renderReview(t, up)
	many := selectOf(t, b, "system|u1|Game.bin")
	if !strings.Contains(many, `<option value="" disabled selected>Choose a system</option>`) {
		t.Fatalf("no empty first option: %s", many)
	}
	if !regexp.MustCompile(`<select[^>]*\brequired\b`).MatchString(many) {
		t.Fatalf("select not required: %s", many)
	}
	one := selectOf(t, b, "system|u1|A.sfc")
	if strings.Contains(one, "Choose a system") || regexp.MustCompile(`<select[^>]*\brequired\b`).MatchString(one) {
		t.Fatalf("one candidate must stay preselected: %s", one)
	}
	for _, want := range []string{"1 file still needs a system.", "files still need a system."} {
		if !strings.Contains(b, want) {
			t.Fatalf("counter text %q missing", want)
		}
	}
	apply := regexp.MustCompile(`<button type="submit"[^>]*>[^<]*(?:<svg.*?</svg>)?Apply`).FindString(b)
	if !strings.Contains(apply, `:disabled="missing > 0"`) {
		t.Fatalf("Apply must be disabled while files need a system: %q", apply)
	}

	// every file has one system: no counter
	up = &roms.Upload{ID: "u2", Files: []roms.StagedFile{{Name: "A.sfc", Candidates: []string{"snes"}}}}
	if b := e.renderReview(t, up); strings.Contains(b, "still need") {
		t.Fatal("counter shown although no file needs a system")
	}
}

func TestReviewConflictRowHasOwnReplace(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Exists.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "A.sfc", Candidates: []string{"snes"}},
		{Name: "Exists.sfc", Candidates: []string{"snes"}},
	}}
	b := e.renderReview(t, up)
	box := regexp.MustCompile(`<input[^>]*name="overwrite\|u1\|Exists\.sfc"[^>]*>`).FindString(b)
	if box == "" || !strings.Contains(box, `type="checkbox"`) || !strings.Contains(box, `class="check replace-one"`) {
		t.Fatalf("per-file replace box: %q", box)
	}
	if strings.Contains(b, `name="overwrite|u1|A.sfc"`) {
		t.Fatal("a row without conflict has a replace box")
	}
	for _, want := range []string{
		"Replace the existing file",
		"A file with this name is already there. Replace it, or skip this file.",
		`hx-disabled-elt="this" data-confirm-label="Discard"`,
	} {
		if !strings.Contains(b, want) {
			t.Fatalf("%q missing", want)
		}
	}
	if strings.Contains(b, "Overwrite existing") {
		t.Fatal("old label still shown")
	}
	// spec 11.3: the switch is client-side only (no name), it ticks the per-file boxes
	if g := regexp.MustCompile(`<input[^>]*name="overwrite"[^>]*>`).FindString(b); g != "" {
		t.Fatalf("the global switch still posts overwrite: %q", g)
	}
	if strings.Contains(b, "Replace all") {
		t.Fatal("one conflict: the row box is enough, no Replace all switch")
	}
	if strings.Contains(b, "chip-num") {
		t.Fatal("review groups still have number chips")
	}
}

// Without a conflict there is no "Replace all" switch (spec 11.3).
func TestReviewNoReplaceAllWithoutConflict(t *testing.T) {
	e := newEnv(t)
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{{Name: "A.sfc", Candidates: []string{"snes"}}}}
	if b := e.renderReview(t, up); strings.Contains(b, "Replace all") {
		t.Fatal("Replace all shown without a conflict")
	}
}

// Two conflicts: the count is in the label.
func TestReviewReplaceAllCount(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/A.sfc", "old")
	e.write(t, "snes/B.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "A.sfc", Candidates: []string{"snes"}},
		{Name: "B.sfc", Candidates: []string{"snes"}},
	}}
	b := e.renderReview(t, up)
	if !strings.Contains(b, "Replace all 2 existing files") || !strings.Contains(b, `querySelectorAll('.replace-one')`) {
		t.Fatal("count or per-file switch missing")
	}
}

func TestCommitReplacesOnlyChosenFiles(t *testing.T) {
	e := newEnv(t)
	e.setState(t, "stopped\n")
	e.write(t, "snes/A.sfc", "old")
	e.write(t, "snes/B.sfc", "old")
	id := e.stageDir(t, "", map[string]string{"A.sfc": "new-a", "B.sfc": "new-b"})
	read := func(n string) string {
		b, _ := os.ReadFile(filepath.Join(e.roms, "snes", n))
		return string(b)
	}
	// only A may replace: B still conflicts, nothing moves
	form := url.Values{"overwrite|" + id + "|A.sfc": {"1"}}
	w := e.do("POST", "/upload/"+id+"/commit", form)
	if w.Code != http.StatusUnprocessableEntity || !strings.Contains(w.Header().Get("HX-Trigger"), "B.sfc") {
		t.Fatalf("code=%d trigger=%q", w.Code, w.Header().Get("HX-Trigger"))
	}
	if strings.Contains(toastFull(t, w.Header().Get("HX-Trigger")).Msg, "A.sfc") {
		t.Fatal("A.sfc may be replaced and is no conflict")
	}
	if read("A.sfc") != "old" || read("B.sfc") != "old" {
		t.Fatal("a file was moved")
	}
	// replace A, skip B
	form.Set("skip|"+id+"|B.sfc", "1")
	if w := e.do("POST", "/upload/"+id+"/commit", form); w.Code != 200 {
		t.Fatalf("code=%d trigger=%q", w.Code, w.Header().Get("HX-Trigger"))
	}
	if read("A.sfc") != "new-a" || read("B.sfc") != "old" {
		t.Fatalf("A=%q B=%q", read("A.sfc"), read("B.sfc"))
	}
}

// Custom templates of older versions post overwrite=1: it still replaces all (spec 11.3).
func TestCommitLegacyOverwriteAll(t *testing.T) {
	e := newEnv(t)
	e.setState(t, "stopped\n")
	e.write(t, "snes/A.sfc", "old")
	e.write(t, "snes/B.sfc", "old")
	id := e.stageDir(t, "", map[string]string{"A.sfc": "new-a", "B.sfc": "new-b"})
	if w := e.do("POST", "/upload/"+id+"/commit", url.Values{"overwrite": {"1"}}); w.Code != 200 {
		t.Fatalf("code=%d trigger=%q", w.Code, w.Header().Get("HX-Trigger"))
	}
	for n, want := range map[string]string{"A.sfc": "new-a", "B.sfc": "new-b"} {
		if b, _ := os.ReadFile(filepath.Join(e.roms, "snes", n)); string(b) != want {
			t.Errorf("%s = %q", n, b)
		}
	}
}
