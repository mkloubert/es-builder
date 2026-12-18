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
	"strings"
	"testing"

	"emulationstation/webui/internal/roms"
)

func TestChangesUndo(t *testing.T) {
	var c Changes
	c.Add(Change{Kind: "delete", System: "snes", Rel: "a.sfc"})
	c.Add(Change{Kind: "rename", System: "snes", Rel: "b.sfc", Name: "B"})
	c.Add(Change{Kind: "delete", System: "psx", Rel: "a.sfc"})
	if c.Undo("snes", "x.sfc") || c.Undo("nes", "a.sfc") {
		t.Error("undo of a game without a change")
	}
	if !c.Undo("snes", "a.sfc") || !c.Undo("snes", "b.sfc") {
		t.Error("undo of a pending delete or rename failed")
	}
	if l := c.List(); len(l) != 1 || l[0].System != "psx" {
		t.Errorf("left: %+v", l)
	}
}

func TestUndoRoute(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/a.sfc", "x")
	e.write(t, "snes/b.sfc", "x")
	e.do("POST", "/games/snes/delete", url.Values{"rel": {"a.sfc"}})
	e.do("POST", "/games/snes/rename", url.Values{"rel": {"b.sfc"}, "name": {"Bee"}})
	b := e.get("/games/snes").Body.String()
	if strings.Count(b, `hx-post="/changes/undo"`) != 2 {
		t.Fatalf("want an Undo form on both changed rows")
	}
	w := e.do("POST", "/changes/undo", url.Values{"system": {"snes"}, "rel": {"a.sfc"}})
	if w.Code != http.StatusOK || toastOf(t, w.Header().Get("HX-Trigger")) != "Change undone." || !strings.Contains(w.Header().Get("HX-Trigger"), "changes-updated") {
		t.Fatalf("undo: %d %v", w.Code, w.Header())
	}
	if w := e.do("POST", "/changes/undo", url.Values{"system": {"snes"}, "rel": {"a.sfc"}}); w.Code != http.StatusNotFound || toastOf(t, w.Header().Get("HX-Trigger")) != "There is no change for this game." {
		t.Errorf("second undo: %d", w.Code)
	}
	for _, v := range []url.Values{
		{"system": {"snes"}, "rel": {"../x.sfc"}},
		{"system": {"snes"}, "rel": {""}},
		{"system": {"nope"}, "rel": {"b.sfc"}},
	} {
		if w := e.do("POST", "/changes/undo", v); w.Code != http.StatusBadRequest {
			t.Errorf("%v: %d", v, w.Code)
		}
	}
	// the file may be gone: the undo still works
	if err := os.Remove(filepath.Join(e.roms, "snes", "b.sfc")); err != nil {
		t.Fatal(err)
	}
	if w := e.do("POST", "/changes/undo", url.Values{"system": {"snes"}, "rel": {"b.sfc"}}); w.Code != http.StatusOK {
		t.Errorf("undo for a gone file: %d", w.Code)
	}
	if b := e.get("/games/snes").Body.String(); strings.Contains(b, `hx-post="/changes/undo"`) {
		t.Error("Undo shown without a change")
	}
}

// The conflict message points to the row box, not to the old global switch (spec 11.3).
func TestConflictMessagePointsToRowBox(t *testing.T) {
	msg := userMessage(&roms.ConflictError{Files: []string{"A.sfc"}})
	if !strings.Contains(msg, "A.sfc") || !strings.Contains(msg, "“Replace the existing file” in its row") || strings.Contains(msg, "Replace all") {
		t.Errorf("message: %q", msg)
	}
}

// Spec 13.1: one line per game on phones: Start and a renamed row's Undo show
// only their icon there and keep a full accessible name.
func TestCompactGameRowsOnPhones(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/A.sfc", "x")
	e.write(t, "snes/B.sfc", "x")
	e.write(t, "snes/C.sfc", "x")
	e.do("POST", "/games/snes/delete", url.Values{"rel": {"A.sfc"}})
	e.do("POST", "/games/snes/rename", url.Values{"rel": {"B.sfc"}, "name": {"Bee"}})
	b := e.get("/games/snes").Body.String()
	for _, want := range []string{
		`aria-label="Start C"`, `<span class="max-md:sr-only">Start</span>`,
		`aria-label="Undo change of Bee"`, `<span class="max-md:sr-only">Undo</span>`,
		`basis-20 md:basis-56`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("games page misses %q", want)
		}
	}
	// the deleted row keeps a visible "Undo" text
	if !strings.Contains(b, `aria-label="Undo change of A"`) || !strings.Contains(b, `<span>Undo</span>`) {
		t.Error("deleted row lost its Undo text")
	}
	if strings.Contains(b, `"min-w-0 flex-1 basis-56`) || strings.Contains(b, "basis-40") {
		t.Error("a name block is still wide on phones")
	}
}
