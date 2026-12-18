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
	"fmt"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"testing"
)

func TestBulkDeleteQueuesAll(t *testing.T) {
	e := newEnv(t)
	for _, n := range []string{"a.sfc", "b.sfc", "sub/c.sfc"} {
		e.write(t, "snes/"+n, "x")
	}
	w := e.do("POST", "/games/snes/delete", url.Values{"rel": {"a.sfc", "b.sfc", "sub/c.sfc"}})
	if w.Code != http.StatusOK {
		t.Fatalf("code %d %q", w.Code, w.Header().Get("HX-Trigger"))
	}
	if got := toastOf(t, w.Header().Get("HX-Trigger")); got != "3 games queued for deletion." {
		t.Errorf("toast %q", got)
	}
	if b := e.do("GET", "/partials/changes", nil).Body.String(); !strings.Contains(b, "3 pending changes") {
		t.Error("not 3 pending changes")
	}
}

func TestBulkDeleteOneBadRelQueuesNothing(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/a.sfc", "x")
	w := e.do("POST", "/games/snes/delete", url.Values{"rel": {"a.sfc", "../../etc/passwd"}})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("code %d", w.Code)
	}
	if b := e.do("GET", "/partials/changes", nil).Body.String(); strings.Contains(b, "pending") {
		t.Error("a change was queued")
	}
}

func TestBulkDeleteLimit(t *testing.T) {
	e := newEnv(t)
	rels := make([]string, 501)
	for i := range rels {
		rels[i] = fmt.Sprintf("g%d.sfc", i)
	}
	w := e.do("POST", "/games/snes/delete", url.Values{"rel": rels})
	if w.Code != http.StatusBadRequest {
		t.Fatalf("code %d", w.Code)
	}
	tm := toastFull(t, w.Header().Get("HX-Trigger"))
	if tm.Kind != toastError || tm.Msg != "Select at most 500 games at once." {
		t.Errorf("toast %+v", tm)
	}
	if w := e.do("POST", "/games/snes/delete", url.Values{}); w.Code != http.StatusBadRequest {
		t.Errorf("no rel: %d", w.Code)
	}
}

func TestGamesListBulkMarkup(t *testing.T) {
	e := newEnv(t)
	e.write(t, "snes/Alpha.sfc", "x")
	b := e.do("GET", "/games/snes", nil).Body.String()
	// one delete needs no dialog: it can be undone with Discard
	if regexp.MustCompile(`hx-post="/games/snes/delete"[^>]*hx-confirm`).MatchString(b) {
		t.Error("the per-row delete still asks for a confirm")
	}
	for _, want := range []string{
		`x-data="gamesBulk()"`,
		`class="check"`, `aria-label="Select Alpha"`, `value="Alpha.sfc"`,
		"Delete selected", "Select all shown", `x-text="sel.length + ' selected'"`,
	} {
		if !strings.Contains(b, want) {
			t.Errorf("games list misses %q", want)
		}
	}
	// scraping is not set up in the test env: no "Scrape selected"
	scrape := strings.Contains(b, `action="/games/snes/scrape"`)
	if strings.Contains(b, "Scrape selected") != scrape {
		t.Errorf("Scrape selected shown = %v, scraping set up = %v", !scrape, scrape)
	}
}

func TestSlashFocusesSearch(t *testing.T) {
	b, err := assets.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	js := string(b)
	if !strings.Contains(js, `e.key !== "/"`) || !strings.Contains(js, `getElementById("q")`) {
		t.Error(`app.js has no "/" shortcut to the search field`)
	}
}
