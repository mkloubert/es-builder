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
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"
)

func TestPowerEndStates(t *testing.T) {
	old := powerDelay
	powerDelay = time.Hour // the action never runs in this test
	t.Cleanup(func() { powerDelay = old })
	rows := []struct {
		path string
		want []string
		not  string
	}{
		{"/system/reboot", []string{"The device is restarting. This page reloads when it is back.", `id="power-panel"`, "data-restart", `x-init="waitRestart()"`, "bar-indeterminate"}, "shutting down"},
		{"/system/poweroff", []string{"The device is shutting down. Wait 30 seconds before you unplug the power.", "To start it again, plug the power back in.", `id="power-panel"`}, "waitRestart"},
	}
	for _, r := range rows {
		e := newEnv(t)
		e.withRunner(&fakeRunner{})
		w := e.do("POST", r.path, nil)
		b := w.Body.String()
		if w.Code != 200 || w.Header().Get("HX-Trigger") != "" {
			t.Errorf("%s: code=%d trigger=%q", r.path, w.Code, w.Header().Get("HX-Trigger"))
		}
		for _, want := range r.want {
			if !strings.Contains(b, want) {
				t.Errorf("%s: lacks %q in %s", r.path, want, b)
			}
		}
		if strings.Contains(b, r.not) {
			t.Errorf("%s: has %q", r.path, r.not)
		}
		// a plain browser keeps the redirect
		req := httptest.NewRequest("POST", r.path, nil)
		req.SetBasicAuth("u", "pw")
		e2 := newEnv(t)
		e2.withRunner(&fakeRunner{})
		if w := serve(e2.h, req); w.Code != http.StatusSeeOther || w.Header().Get("Location") != "/system" {
			t.Errorf("%s plain: code=%d loc=%q", r.path, w.Code, w.Header().Get("Location"))
		}
	}
}

// "Restart now" in the update section replaces that section; the end state
// takes its id, so the page never has two "power-panel" elements.
func TestPowerDoneTakesTheTargetID(t *testing.T) {
	old := powerDelay
	powerDelay = time.Hour
	t.Cleanup(func() { powerDelay = old })
	for target, want := range map[string]string{"update-section": `id="update-section"`, "power-panel": `id="power-panel"`, "": `id="power-panel"`} {
		e := newEnv(t)
		e.withRunner(&fakeRunner{})
		req := httptest.NewRequest("POST", "/system/reboot", nil)
		req.Header.Set("HX-Request", "true")
		if target != "" {
			req.Header.Set("HX-Target", target)
		}
		req.SetBasicAuth("u", "pw")
		b := serve(e.h, req).Body.String()
		if strings.Count(b, ` id="`) != 1 || !strings.Contains(b, want) {
			t.Errorf("target %q: %s", target, b)
		}
	}
}

func TestPowerPanelTargetsItself(t *testing.T) {
	b, err := os.ReadFile("templates/partials/power.html")
	if err != nil {
		t.Fatal(err)
	}
	if strings.Count(string(b), `hx-target="#power-panel"`) != 2 {
		t.Error("restart and shut down must swap the power panel")
	}
	sys, err := os.ReadFile("templates/system.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(sys), `{{template "power_panel"}}`) {
		t.Error("system page does not use the power panel")
	}
}

func TestUpdateOKHasRestartButton(t *testing.T) {
	b, err := os.ReadFile("templates/partials/update.html")
	if err != nil {
		t.Fatal(err)
	}
	u := string(b)
	for _, want := range []string{
		`{{if eq .StatusKind "ok"}}<form method="post" action="/system/reboot" hx-post="/system/reboot" hx-target="#update-section"`,
		`data-confirm-label="Restart"><button class="btn btn-primary">{{icon "rotate-ccw"}}Restart now</button>`,
		"The web UI restarts during the update. This page reconnects by itself.",
	} {
		if !strings.Contains(u, want) {
			t.Errorf("update.html lacks %q", want)
		}
	}
}
