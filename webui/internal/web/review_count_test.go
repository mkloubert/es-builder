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
	"strings"
	"testing"

	"emulationstation/webui/internal/roms"
)

// Spec 12.1: a main file needs a decision only while a choice is open; a
// note alone is no choice.
func TestReviewCountRule(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Exists.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "Ready.sfc", Candidates: []string{"snes"}},
		{Name: "Odd.nes", Candidates: []string{"nes"}, Note: "folder snes does not accept .nes"},
		{Name: "Mixed.sh", Candidates: []string{"ports"}, Note: "folder snes does not accept .sh. " + roms.NoteScript},
		{Name: "Two.bin", Candidates: []string{"psx", "snes"}},
		{Name: "Exists.sfc", Candidates: []string{"snes"}},
		{Name: "None.xyz"},
		{Name: "Doom.sh", Candidates: []string{"ports"}, Note: roms.NoteScript},
		{Name: "junk.txt", Discarded: true},
	}}
	s := &Server{d: e.d, changes: &Changes{}}
	v := s.buildReview([]*roms.Upload{up})
	if v.ReadyN != 2 || v.DecideN != 5 || v.SkippedN != 1 {
		t.Errorf("ready=%d decide=%d skipped=%d, want 2 5 1", v.ReadyN, v.DecideN, v.SkippedN)
	}
	if v.Summary != "2 files ready, 5 files need a decision, 1 file skipped" {
		t.Errorf("summary %q", v.Summary)
	}
}

// The page counts again in the browser; rows carry what the count needs.
func TestReviewCountMarkup(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Exists.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "Exists.sfc", Candidates: []string{"snes"}},
		{Name: "None.xyz"},
		{Name: "Doom.sh", Candidates: []string{"ports"}, Note: "folder snes does not accept .sh. " + roms.NoteScript},
		{Name: "junk.txt", Discarded: true},
	}}
	b := e.renderReview(t, up)
	for _, want := range []string{
		`data-skipped="1"`, `x-ref="line"`, `reviewLine(`,
		`data-review-row`, `data-review-row data-nosys`, `data-review-row data-script`,
		`x-model="replace"`,
		`The existing file will be replaced.`,
		`A file with this name is already there. Replace it, or skip this file.`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("review page misses %q", want)
		}
	}
	if strings.Count(b, "data-review-row") != 3 {
		t.Errorf("want 3 rows with data-review-row, got %d", strings.Count(b, "data-review-row"))
	}
	js := appJS(t)
	for _, want := range []string{"window.reviewLine = function (root)", `" need a decision"`, `" needs a decision"`, `'input[name^="skip|"]'`, `row.hasAttribute("data-script")`} {
		if !strings.Contains(js, want) {
			t.Errorf("app.js misses %q", want)
		}
	}
}

// "Replace all" fires change, so x-model and the count follow (spec 12.1).
func TestReplaceAllDispatchesChange(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/A.sfc", "old")
	e.write(t, "snes/B.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "A.sfc", Candidates: []string{"snes"}},
		{Name: "B.sfc", Candidates: []string{"snes"}},
	}}
	if b := e.renderReview(t, up); !strings.Contains(b, `dispatchEvent(new Event('change', { bubbles: true }))`) {
		t.Error("Replace all does not dispatch change")
	}
}

// Spec 13.3: the count line is three badges; a skipped row dims and disables
// its fields.
func TestReviewBadgesAndSkip(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Exists.sfc", "old")
	up := &roms.Upload{ID: "u1", Files: []roms.StagedFile{
		{Name: "A.sfc", Candidates: []string{"snes"}},
		{Name: "Exists.sfc", Candidates: []string{"snes"}},
	}}
	b := e.renderReview(t, up)
	for _, want := range []string{
		`<span class="badge badge-ok" x-text="n.ready + ' ready'">1 ready</span>`,
		`<span class="badge badge-warn" :class="{ 'badge-warn': n.decide > 0 }"`,
		`>1 needs a decision</span>`,
		`<span class="badge" x-text="n.skipped + ' skipped'">0 skipped</span>`,
		`n: { ready: 1, decide: 1, skipped: 0 }`, `this.n = reviewCounts(this.$root)`, `if (this.$refs.line.textContent !== l)`,
		`<p class="sr-only" x-ref="line" aria-live="polite">`,
		`:disabled="skip"`, `:class="skip && 'opacity-50'"`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("review page misses %q", want)
		}
	}
	// no decision open: the badge is plain
	up2 := &roms.Upload{ID: "u2", Files: []roms.StagedFile{{Name: "A.sfc", Candidates: []string{"snes"}}}}
	if b := e.renderReview(t, up2); !strings.Contains(b, `<span class="badge" :class="{ 'badge-warn': n.decide > 0 }"`) {
		t.Error("0 decisions still warns")
	}
	if !strings.Contains(appJS(t), "window.reviewCounts = function (root)") {
		t.Error("app.js has no reviewCounts")
	}
}
