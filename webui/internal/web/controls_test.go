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
	"net/url"
	"os"
	"regexp"
	"strings"
	"testing"
)

// Spec 11.5: round radios, one label style, toasts move up on phones.
func TestRoundRadiosAndToastOffset(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	for _, sel := range []string{".radio", ".radio:checked::after"} {
		if r := cssRule(t, css, sel); !strings.Contains(r, "border-radius: 50%") {
			t.Errorf("%s is not round: %q", sel, r)
		}
	}
	if r := cssRule(t, css, ".check:checked::after"); strings.Contains(r, "50%") {
		t.Error(".check turned round")
	}
	if !regexp.MustCompile(`body\.selecting #toasts, body:has\(#changes-banner > section\) #toasts \{[^}]*top:[^}]*bottom: auto`).MatchString(css) {
		t.Error("toasts do not move up while a phone bar is shown")
	}
}

func TestNetworkRadiosUseTheChoiceLabel(t *testing.T) {
	e, _ := netEnv(t, showOut("client", "Home", "Hot"))
	b := e.get("/network").Body.String()
	for _, v := range []string{"client", "hotspot"} {
		re := regexp.MustCompile(`<label class="choice">\s*<input class="radio" type="radio" name="mode" value="` + v + `"`)
		if !re.MatchString(b) {
			t.Errorf("mode %s radio has no choice label", v)
		}
	}
	src, err := assets.ReadFile("templates/partials/system_shared.html")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(src), `class="choice"`) {
		t.Error("CPU speed radios do not use the choice label")
	}
}

func TestToastsHaveAnID(t *testing.T) {
	e := newEnv(t)
	if b := e.get("/").Body.String(); !strings.Contains(b, `<div id="toasts" class="pointer-events-none fixed`) {
		t.Error("toast region has no id")
	}
}

// The "A game is running" dialog focuses Cancel and keeps Tab inside (spec 11.5).
func TestForceDialogFocusAndTrap(t *testing.T) {
	e := newEnv(t)
	rom := e.write(t, "snes/Mario.sfc", "rom")
	e.spawnGame(t, "snes", rom)
	w := e.do("POST", "/games/snes/launch", url.Values{"rel": {"Mario.sfc"}})
	if w.Code != http.StatusConflict {
		t.Fatalf("code %d", w.Code)
	}
	b := w.Body.String()
	if !strings.Contains(b, `@keydown.tab.window="open && trapFocus($event, $el)"`) {
		t.Error("force dialog has no focus trap")
	}
	cancel := regexp.MustCompile(`<button type="button"[^\n]*?class="btn">Cancel</button>`).FindString(b)
	if !strings.Contains(cancel, "$el.focus()") {
		t.Errorf("Cancel has no focus: %q", cancel)
	}
	danger := regexp.MustCompile(`<button[^\n]*?btn-danger[^\n]*?>`).FindString(b)
	if strings.Contains(danger, "focus") {
		t.Errorf("the danger button still takes the focus: %q", danger)
	}
}

func TestBarClass(t *testing.T) {
	for _, c := range []struct {
		pct  int
		want string
	}{{0, "is-ok"}, {79, "is-ok"}, {80, "is-warn"}, {94, "is-warn"}, {95, ""}, {100, ""}} {
		if got := barClass(c.pct); got != c.want {
			t.Errorf("barClass(%d) = %q, want %q", c.pct, got, c.want)
		}
	}
	src, err := assets.ReadFile("templates/partials/status.html")
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(string(src), `<span class="{{barClass`); n != 2 {
		t.Errorf("status uses barClass %d times, want 2 (RAM, storage)", n)
	}
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(b), ".bar > .is-warn") {
		t.Error("no warn color for bars")
	}
}

// Spec 13.3: a disabled primary button is an outline, not a filled block.
func TestDisabledPrimaryIsOutline(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	r := cssRule(t, css, ".btn-primary:disabled, .btn-primary:disabled:hover")
	if !strings.Contains(r, "background: transparent") {
		t.Errorf(".btn-primary:disabled = %q", r)
	}
	// it must come after the hover and danger fills of the same weight
	if at := strings.Index(css, ".btn-primary:disabled, "); at < strings.Index(css, ".btn-primary:hover") || at < strings.Index(css, ".btn-danger.btn-primary") {
		t.Error("the disabled rule comes before a primary fill rule")
	}
}

// Spec 12.3: System tabs wrap on phones.
func TestTabsWrapOnPhones(t *testing.T) {
	b, err := os.ReadFile("../../assets/input.css")
	if err != nil {
		t.Fatal(err)
	}
	css := string(b)
	i := strings.Index(css, "@media (max-width: 767px)")
	if i < 0 {
		t.Fatal("no phone block")
	}
	if !regexp.MustCompile(`\.tabs \{[^}]*flex-wrap: wrap`).MatchString(css[i:]) {
		t.Error(".tabs does not wrap on phones")
	}
}

// Spec 12.3: "Show missing only" starts on and hides OK and optional rows.
func TestBiosMissingOnlySwitch(t *testing.T) {
	e := newEnv(t)
	e.cfg.Paths.BIOS = t.TempDir() // empty: required files are missing
	b := e.get("/bios").Body.String()
	for _, want := range []string{`x-data="{ only: true }"`, `x-model="only"`, "Show missing only", `x-show="!only"`, `x-show="!only || `} {
		if !strings.Contains(b, want) {
			t.Errorf("BIOS page misses %q", want)
		}
	}
	// a row that is missing and required is never hidden
	row := regexp.MustCompile(`<li[^>]*>\s*<span[^>]*title="scph5501.bin"`).FindString(b)
	if row == "" || strings.Contains(row, "x-show") {
		t.Errorf("required missing row: %q", row)
	}
	// without missing files there is no switch
	s, _ := newServer(e.d)
	w := httptest.NewRecorder()
	s.page(w, httptest.NewRequest("GET", "/bios", nil), "bios", "BIOS", biosView{Groups: []biosGroup{{Name: "PlayStation", Rows: []biosRow{{File: "a.bin", State: "ok"}}}}})
	if strings.Contains(w.Body.String(), "Show missing only") {
		t.Error("switch shown without missing files")
	}
}
