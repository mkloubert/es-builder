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
	"html"
	"net/http/httptest"
	"regexp"
	"strings"
	"testing"
)

// Spec 6.4: system tabs in a fixed order, the ARIA tabs pattern, the tab in
// the URL hash.
func TestSystemTabsOrderAndARIA(t *testing.T) {
	e := newEnv(t)
	b := e.get("/system").Body.String()
	tabRe := regexp.MustCompile(`<button type="button" role="tab" id="tab-([a-z]+)" aria-controls="panel-([a-z]+)"[^>]*>([^<]+)</button>`)
	var names, labels []string
	for _, m := range tabRe.FindAllStringSubmatch(b, -1) {
		if m[1] != m[2] {
			t.Errorf("tab %s controls panel %s", m[1], m[2])
		}
		if !strings.Contains(m[0], `:tabindex="tab === '`+m[1]+`' ? 0 : -1"`) {
			t.Errorf("tab %s has no roving tabindex: %s", m[1], m[0])
		}
		names, labels = append(names, m[1]), append(labels, m[3])
	}
	// The test device has no CPU limit support.
	if got := strings.Join(names, ","); got != "updates,power,logs,bans,webui" {
		t.Errorf("tab order = %s", got)
	}
	if got := strings.Join(labels, ","); got != "Updates,Power,Logs,Blocked logins,Web UI" {
		t.Errorf("tab labels = %s", got)
	}
	if !strings.Contains(html.UnescapeString(b), `x-data="tabs(['updates','power','logs','bans','webui'])"`) {
		t.Error("tabs component is not set up with the tab names")
	}
	panelRe := regexp.MustCompile(`<section id="panel-([a-z]+)" role="tabpanel" aria-labelledby="tab-([a-z]+)"[^>]*>`)
	panels := panelRe.FindAllStringSubmatch(b, -1)
	if len(panels) != 5 {
		t.Fatalf("%d tab panels, want 5", len(panels))
	}
	for i, m := range panels {
		if m[1] != m[2] {
			t.Errorf("panel %s labelled by tab %s", m[1], m[2])
		}
		if hidden := strings.Contains(m[0], `style="display:none"`); hidden != (i > 0) {
			t.Errorf("panel %s: hidden = %v; only the first panel is shown before Alpine runs", m[1], hidden)
		}
	}
	// With CPU support the CPU tab comes after Logs.
	d, _ := newDeps(t)
	cpuRoot(t, &d, pi4Model, "1000000")
	bc := serve(NewHandler(d), authed(httptest.NewRequest("GET", "/system", nil))).Body.String()
	var withCPU []string
	for _, m := range tabRe.FindAllStringSubmatch(bc, -1) {
		withCPU = append(withCPU, m[1])
	}
	if got := strings.Join(withCPU, ","); got != "updates,power,logs,cpu,bans,webui" {
		t.Errorf("tab order with CPU = %s", got)
	}
	js, err := assets.ReadFile("static/app.js")
	if err != nil {
		t.Fatal(err)
	}
	for _, want := range []string{"window.tabs = function", "history.replaceState", "hashchange", `"ArrowRight"`, `"ArrowLeft"`, `"Home"`, `"End"`} {
		if !strings.Contains(string(js), want) {
			t.Errorf("app.js tabs lacks %s", want)
		}
	}
}
