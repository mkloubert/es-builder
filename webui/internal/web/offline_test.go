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
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

// The status buttons keep stable ids, so htmx keeps the focus when the
// polling swaps the block (spec 4.4).
func TestStatusButtonsHaveStableIDs(t *testing.T) {
	d, _ := newDeps(t)
	writeRun(t, d, "state", "es\n")
	uid := os.Getuid()
	d.ES.Procs = procList{
		{PID: 100, PPID: 1, UID: uid, Exe: testESBinary},
		{PID: 102, PPID: 100, UID: uid, Args: []string{"/bin/bash", testRunCommand, "0", "_SYS_", "c64", "/r/FOO.d64"}},
	}
	d.ES.InfoFile = filepath.Join(d.ES.RunDir, "runcommand.info")
	if err := os.WriteFile(d.ES.InfoFile, []byte("c64\nvice-x64\n/r/FOO.d64\ncmd\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	b := serve(NewHandler(d), authed(httptest.NewRequest("GET", "/partials/status", nil))).Body.String()
	for _, id := range []string{"st-stop-game", "st-restart-es", "st-stop-es"} {
		if n := strings.Count(b, `id="`+id+`"`); n != 1 {
			t.Errorf("id %q found %d times", id, n)
		}
	}
	if !strings.Contains(b, "!document.hidden") || !strings.Contains(b, "page-visible from:body") {
		t.Errorf("polling does not pause on a hidden page: %s", b)
	}
}

func TestOfflineStateMarkup(t *testing.T) {
	layout, err := os.ReadFile("templates/layout.html")
	if err != nil {
		t.Fatal(err)
	}
	js, err := os.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	upd, err := os.ReadFile("templates/partials/update.html")
	if err != nil {
		t.Fatal(err)
	}
	l, j := string(layout), string(js)
	if !strings.Contains(l, `id="offline-banner"`) || !strings.Contains(l, "The device is not reachable. This page reconnects by itself.") {
		t.Error("layout lacks the offline banner")
	}
	for _, gone := range []string{"Server not reachable.", `"Action failed (error "`} {
		if strings.Contains(j, gone) {
			t.Errorf("app.js still has %q", gone)
		}
	}
	for _, want := range []string{"The device is not reachable. Check the connection and try again.", "That did not work. Try again.", "isPolling", "visibilitychange", "page-visible"} {
		if !strings.Contains(j, want) {
			t.Errorf("app.js lacks %q", want)
		}
	}
	if !strings.Contains(string(upd), `every 2s [!document.hidden]`) {
		t.Error("update polling does not pause on a hidden page")
	}
}
